import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../connectivity/esp32_socket_service.dart';
import '../connectivity/esp32_ble_service.dart';
import '../data/telemetry_repository.dart';
import '../data/settings_repository.dart';
import '../engine/gait_timing_engine.dart';
import '../models/gait_metrics.dart';
import '../models/telemetry_sample.dart';
import '../time/clock.dart';
import 'telemetry_state.dart';

/// The single controller every screen reads from. It owns:
///   - the live ESP32 links (Wi-Fi WebSocket and BLE),
///   - the shared [GaitTimingEngine] both feed into,
///   - and periodic flushing of samples into [TelemetryRepository].
///
/// Data only ever comes from the insole. The synthetic gait simulator that
/// earlier builds carried was removed so nothing on screen can be mistaken
/// for a measurement when it is not one.
class TelemetryController extends StateNotifier<TelemetryState> {
  final Esp32SocketService socket;
  final Esp32BleService ble;
  final GaitTimingEngine engine;
  final TelemetryRepository repository;
  final SettingsRepository settings;
  final MonotonicClock clock;

  StreamSubscription<Esp32ConnectionState>? _socketSub;
  StreamSubscription<Esp32ConnectionState>? _bleSub;
  Timer? _flushTimer;
  Timer? _staleTimer;

  /// When the link opened or last delivered a frame, on [clock].
  int? _lastHeardMs;

  final List<TelemetrySample> _pendingSamples = [];
  Map<String, dynamic>? _lastSocketPacket;
  Map<String, dynamic>? _lastBlePacket;

  final ClockSync _clockSync = ClockSync();
  final StreamController<TimedContactEvent> _contactEvents =
      StreamController<TimedContactEvent>.broadcast();

  /// Contact events from valid frames, placed on [clock]. The fitness tests
  /// listen here.
  Stream<TimedContactEvent> get contactEvents => _contactEvents.stream;

  TelemetryController({
    required this.socket,
    required this.ble,
    required this.engine,
    required this.repository,
    required this.settings,
    required this.clock,
  }) : super(TelemetryState.initial()) {
    _socketSub = socket.stateStream.listen(_onSocketState);
    _bleSub = ble.stateStream.listen(_onBleState);
    _flushTimer = Timer.periodic(const Duration(seconds: 1), (_) => _flush());
    _staleTimer = Timer.periodic(
        const Duration(milliseconds: 500), (_) => _updateStale());
    state = state.copyWith(datasetCount: repository.sampleCount);
  }

  Future<void> connectLive() async {
    engine.reset();
    await ble.disconnect();
    socket.connect();
  }

  Future<void> connectBle() async {
    engine.reset();
    await socket.disconnect();
    await ble.connect();
  }

  void disconnectLive() {
    unawaited(socket.disconnect());
    unawaited(ble.disconnect());
  }

  Future<void> tareLive() async {
    if (ble.state.isConnected) {
      await ble.tare();
    } else {
      socket.tare();
    }
  }

  void _onSocketState(Esp32ConnectionState socketState) {
    _onTransportState(socketState, TelemetrySource.ws);
  }

  void _onBleState(Esp32ConnectionState bleState) {
    _onTransportState(bleState, TelemetrySource.ble);
  }

  void _onTransportState(
      Esp32ConnectionState connectionState, TelemetrySource source) {
    if (connectionState.isConnected && !state.isConnected) {
      _lastHeardMs = clock.nowMs;
    }
    state = state.copyWith(
      isConnected: connectionState.isConnected,
      isConnecting: connectionState.isConnecting,
      connectionError: connectionState.error,
      clearConnectionError: connectionState.error == null,
      activeUrl: connectionState.activeUrl,
      lastMessageAt: connectionState.lastMessageAt,
      // A link that is down says nothing about the insole: do not carry the
      // last verdict over to whatever connects next.
      measurementValidity: connectionState.isConnected ? null : 'unknown',
    );
    _updateStale();

    final packetMap = connectionState.latestPacket;
    if (packetMap == null) return;

    // Connection-state updates retain the latest packet for UI display. Only
    // a newly decoded map is a new observation; otherwise a reconnect/error
    // update would enqueue the same sample again.
    if (source == TelemetrySource.ws) {
      if (identical(_lastSocketPacket, packetMap)) return;
      _lastSocketPacket = packetMap;
    } else {
      if (identical(_lastBlePacket, packetMap)) return;
      _lastBlePacket = packetMap;
    }

    final arrivedMs = clock.nowMs;
    // Every frame counts here, so a calibrating insole does not look stale.
    _lastHeardMs = arrivedMs;
    _updateStale();
    final deviceMs = (packetMap['deviceTimestampMs'] as num?)?.toInt();
    if (deviceMs != null) {
      _clockSync.observe(deviceMs: deviceMs, phoneMs: arrivedMs);
    }

    final reported = packetMap['validity'];
    final validity = reported is String ? reported : 'unknown';
    state = state.copyWith(
      measurementValidity: validity,
      imuClipped: packetMap['imuClipped'] == true,
    );

    // The ESP32 owns calibration. An uncalibrated or in-progress frame is a
    // status frame, not evidence, and must not reach the timing engine or
    // the persisted research dataset. A new tare also restarts the firmware's
    // contact detector, so the engine starts over with it.
    if (validity != 'valid') {
      engine.reset();
      state = state.copyWith(metrics: GaitMetrics.idle());
      return;
    }

    state = state.copyWith(metrics: engine.process(packetMap));
    _enqueueSample(packetMap, source);
    _publishContactEvents(packetMap['events'], arrivedMs);
  }

  /// Marks the stream stale when the link is open but silent (e.g. the insole
  /// lost power and the socket has not noticed yet).
  void _updateStale() {
    final last = _lastHeardMs;
    final isStale = state.isConnected &&
        (last == null ||
            clock.nowMs - last > telemetryStaleAfter.inMilliseconds);
    if (isStale != state.isStale) state = state.copyWith(isStale: isStale);
  }

  void _publishContactEvents(Object? rawEvents, int arrivedMs) {
    if (rawEvents is! List || !_contactEvents.hasListener) return;
    for (final raw in rawEvents) {
      final event = ContactEvent.parse(raw);
      if (event == null) continue;
      final phoneMs = _clockSync.toPhone(event.deviceMs) ?? arrivedMs;
      _contactEvents.add(
          TimedContactEvent(event, phoneMs > arrivedMs ? arrivedMs : phoneMs));
    }
  }

  void _enqueueSample(Map<String, dynamic> packet, TelemetrySource source) {
    double reading(String key) => (packet[key] as num?)?.toDouble() ?? 0;
    final events = packet['events'];
    _pendingSamples.add(TelemetrySample(
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      source: source,
      sessionId: settings.sessionId,
      trialId: settings.trialId,
      mode: TelemetryMode.live,
      heel: reading('heel'),
      inner: reading('inner'),
      outer: reading('outer'),
      toe: reading('toe'),
      impact: (packet['impact'] as num?)?.toDouble() ?? reading('piezo'),
      pitch: reading('pitch'),
      roll: reading('roll'),
      accZ: (packet['accZ'] as num?)?.toDouble() ?? 9.8,
      deviceTimestampMs: (packet['deviceTimestampMs'] as num?)?.toInt(),
      contact: (packet['contact'] as num?)?.toInt() ?? 0,
      events: events is List ? events.whereType<String>().join(' ') : '',
    ));
  }

  Future<void> _flush() async {
    if (_pendingSamples.isEmpty) return;
    final batch = List<TelemetrySample>.from(_pendingSamples);
    _pendingSamples.clear();
    try {
      await repository.insertSamples(batch);
      state = state.copyWith(
        datasetCount: repository.sampleCount,
        datasetStatus: 'Saved ${batch.length} samples',
      );
    } catch (_) {
      state =
          state.copyWith(datasetStatus: 'Dataset write failed - will retry');
      _pendingSamples.insertAll(0, batch);
    }
  }

  Future<void> clearDataset() async {
    await repository.clear();
    state = state.copyWith(datasetCount: 0, datasetStatus: 'Dataset cleared');
  }

  @override
  void dispose() {
    // Note: `socket` itself is disposed by `esp32SocketServiceProvider`'s own
    // `ref.onDispose`, not here - it is a separately-provided singleton this
    // controller merely listens to.
    _socketSub?.cancel();
    _bleSub?.cancel();
    _flushTimer?.cancel();
    _staleTimer?.cancel();
    _contactEvents.close();
    super.dispose();
  }
}
