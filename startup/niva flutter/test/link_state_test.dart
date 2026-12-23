import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:niva/core/connectivity/esp32_ble_service.dart';
import 'package:niva/core/connectivity/esp32_socket_service.dart';
import 'package:niva/core/data/settings_repository.dart';
import 'package:niva/core/data/telemetry_repository.dart';
import 'package:niva/core/fitness/fitness_trial.dart';
import 'package:niva/core/providers/app_providers.dart';
import 'package:niva/core/providers/telemetry_state.dart';
import 'package:niva/features/dashboard/dashboard_screen.dart';
import 'package:niva/features/device/device_screen.dart';
import 'package:niva/features/trends/trends_screen.dart';
import 'package:niva/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

/// The link must never pass off old, missing or untared readings as live.
void main() {
  Map<String, dynamic> frame(String? validity, {int deviceMs = 1000}) => {
        'deviceTimestampMs': deviceMs,
        'heel': 0,
        'inner': 0,
        'outer': 0,
        'toe': 0,
        if (validity != null) 'validity': validity,
        'events': const <String>[],
      };

  group('TelemetryState', () {
    final connected = TelemetryState.initial().copyWith(isConnected: true);

    test('is live only with fresh frames from a tared insole', () {
      final live = connected.copyWith(measurementValidity: 'valid');
      expect(live.isLive, isTrue);
      expect(live.linkLabel, 'LIVE TELEMETRY');
      expect(live.copyWith(isStale: true).isLive, isFalse);
      expect(live.copyWith(isConnected: false).isLive, isFalse);
    });

    test('says why an untared insole is not live', () {
      final state = connected.copyWith(measurementValidity: 'uncalibrated');
      expect(state.isLive, isFalse);
      expect(state.linkLabel, 'INSOLE UNCALIBRATED: NOT MEASURING');
    });

    test('a silent link is stale whatever the insole last said', () {
      for (final validity in ['valid', 'uncalibrated']) {
        final state =
            connected.copyWith(isStale: true, measurementValidity: validity);
        expect(state.linkLabel, startsWith('STALE'));
      }
    });
  });

  group('TelemetryController', () {
    late _FakeSocket socket;
    late _CountingRepository repository;
    late FakeClock clock;
    late ProviderContainer container;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final settings = SettingsRepository();
      await settings.init();
      socket = _FakeSocket(settings);
      repository = _CountingRepository();
      clock = FakeClock();
      container = ProviderContainer(overrides: [
        settingsRepositoryProvider.overrideWithValue(settings),
        telemetryRepositoryProvider.overrideWithValue(repository),
        esp32SocketServiceProvider.overrideWithValue(socket),
        esp32BleServiceProvider.overrideWithValue(_FakeBle()),
        monotonicClockProvider.overrideWithValue(clock),
      ]);
      container.read(telemetryControllerProvider.notifier);
    });
    tearDown(() => container.dispose());

    TelemetryState state() => container.read(telemetryControllerProvider);
    InsoleMode mode() => container.read(insoleStatusProvider).mode;
    Future<void> staleCheck() =>
        Future<void>.delayed(const Duration(milliseconds: 600));

    test('a link that goes silent turns stale, then recovers', () async {
      await socket.receive(frame('valid'));
      expect(state().isLive, isTrue);
      expect(mode(), InsoleMode.watching);

      clock.nowMs = 2000;
      await staleCheck();
      expect(state().isStale, isFalse, reason: 'exactly 2 s is not over 2 s');

      clock.nowMs = 2001;
      await staleCheck();
      expect(state().isStale, isTrue);
      expect(mode(), InsoleMode.notConnected,
          reason: 'a balance test must not count on a silent insole');

      await socket.receive(frame('valid', deviceMs: 3000));
      expect(state().isStale, isFalse);
      expect(mode(), InsoleMode.watching);
    });

    test('a calibrating insole is not stale and its zeros are not stored',
        () async {
      for (var i = 0; i < 4; i++) {
        clock.nowMs += 1500;
        await socket.receive(frame('calibrating', deviceMs: 1000 + i * 1500));
        expect(state().isStale, isFalse);
      }
      await socket.receive(frame(null, deviceMs: 9000));
      await socket.receive({...frame('valid', deviceMs: 9500), 'validity': 1});
      expect(state().isLive, isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      expect(repository.stored, 0);
    });

    test('a connection change does not store the last frame again', () async {
      await socket.receive(frame('valid'));
      await socket.repeatState();
      await socket.repeatState();
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      expect(repository.stored, 1);
    });

    test('a dropped link forgets what the insole last said', () async {
      await socket.receive(frame('valid'));
      await socket.drop();
      expect(state().measurementValidity, 'unknown');
      expect(state().linkLabel, 'NOT CONNECTED');
    });
  });

  group('screens fit a small phone at 200% text and label a silent link', () {
    final screens = {
      'Today': const DashboardScreen(),
      'Trends': const TrendsScreen(),
      'Device': const DeviceScreen(),
    };
    for (final MapEntry(key: name, value: screen) in screens.entries) {
      testWidgets(name, (tester) async {
        tester.view.physicalSize = const Size(320, 6000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        SharedPreferences.setMockInitialValues({});
        final settings = SettingsRepository();
        await settings.init();
        final socket = _FakeSocket(settings);
        final clock = FakeClock();
        await tester.pumpWidget(ProviderScope(
          overrides: [
            settingsRepositoryProvider.overrideWithValue(settings),
            telemetryRepositoryProvider
                .overrideWithValue(_CountingRepository()),
            esp32SocketServiceProvider.overrideWithValue(socket),
            esp32BleServiceProvider.overrideWithValue(_FakeBle()),
            monotonicClockProvider.overrideWithValue(clock),
          ],
          child: MaterialApp(
            theme: AppTheme.light,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
            home: Scaffold(body: screen),
          ),
        ));
        unawaited(socket.receive(frame('valid')));
        await tester.pump();
        await tester.pump();
        expect(find.text('LIVE TELEMETRY'), findsOneWidget);
        expect(tester.takeException(), isNull);

        clock.nowMs = 2001;
        await tester.pump(const Duration(milliseconds: 600));
        expect(find.text('STALE: NO DATA FOR OVER 2 S'), findsOneWidget);
        expect(find.textContaining('validity: valid'), findsNothing);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 2));
      });
    }
  });

  test('connecting twice leaves one socket, so frames arrive once', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final sockets = <WebSocket>[];
    var closed = 0;
    server.listen((request) async {
      final ws = await WebSocketTransformer.upgrade(request);
      sockets.add(ws);
      ws.listen((_) {}, onDone: () => closed++);
    });
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsRepository();
    await settings.init();
    await settings.setWsUrl('ws://127.0.0.1:${server.port}');
    final service = Esp32SocketService(settings);
    final packets = <Object>[];
    final sub = service.stateStream.listen((s) {
      final packet = s.latestPacket;
      if (packet != null && !packets.any((p) => identical(p, packet))) {
        packets.add(packet);
      }
    });

    service.connect();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    service.connect();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(sockets, hasLength(2));
    expect(closed, 1, reason: 'the first socket is closed');
    for (final ws in sockets) {
      ws.add(jsonEncode(frame('valid')));
    }
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(packets, hasLength(1));

    await sub.cancel();
    service.dispose();
    await server.close(force: true);
  });
}

class _FakeSocket extends Esp32SocketService {
  _FakeSocket(super.settings);

  final _states = StreamController<Esp32ConnectionState>.broadcast();
  Esp32ConnectionState _last = const Esp32ConnectionState();

  @override
  Stream<Esp32ConnectionState> get stateStream => _states.stream;

  Future<void> _send(Esp32ConnectionState next) async {
    _last = next;
    _states.add(next);
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> receive(Map<String, dynamic> packet) => _send(_last.copyWith(
      isConnected: true, lastMessageAt: DateTime.now(), latestPacket: packet));
  Future<void> repeatState() => _send(_last.copyWith(isConnecting: false));
  Future<void> drop() => _send(_last.copyWith(isConnected: false));
}

class _FakeBle extends Fake implements Esp32BleService {
  @override
  Stream<Esp32ConnectionState> get stateStream => const Stream.empty();
}

class _CountingRepository extends TelemetryRepository {
  int stored = 0;

  @override
  int get sampleCount => stored;

  @override
  Future<void> insertSamples(List samples) async => stored += samples.length;
}
