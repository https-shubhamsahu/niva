import '../models/gait_metrics.dart';

/// No frame for longer than this while connected means the readings on
/// screen are stale (the firmware streams at 20 Hz, so 2 s is 40 frames).
const telemetryStaleAfter = Duration(seconds: 2);

/// UI-facing snapshot combining live connection status and the latest
/// derived timing frame. One StateNotifier (see `telemetry_controller.dart`)
/// owns all of this so every screen reads from a single source of truth
/// instead of re-deriving it from raw packets.
class TelemetryState {
  final bool isConnected;
  final bool isConnecting;
  final String? connectionError;
  final String activeUrl;
  final DateTime? lastMessageAt;

  /// Connected, but no frame for over [telemetryStaleAfter].
  final bool isStale;
  final String measurementValidity;
  final bool imuClipped;
  final GaitMetrics metrics;
  final int datasetCount;
  final String datasetStatus;

  const TelemetryState({
    this.isConnected = false,
    this.isConnecting = false,
    this.connectionError,
    this.activeUrl = '',
    this.lastMessageAt,
    this.isStale = false,
    this.measurementValidity = 'unknown',
    this.imuClipped = false,
    required this.metrics,
    this.datasetCount = 0,
    this.datasetStatus = 'Dataset idle',
  });

  factory TelemetryState.initial() =>
      TelemetryState(metrics: GaitMetrics.idle());

  bool get isMeasurementValid => measurementValidity == 'valid';

  /// Fresh frames that the insole marks valid are arriving. A connected but
  /// silent link ([isStale]), or an insole that is not tared, is not live.
  bool get isLive => isConnected && !isStale && isMeasurementValid;

  /// One status line for every screen, so stale data is always labelled.
  String get linkLabel {
    if (isConnected && isStale) return 'STALE: NO DATA FOR OVER 2 S';
    if (isConnected && !isMeasurementValid) {
      return 'INSOLE ${measurementValidity.toUpperCase()}: NOT MEASURING';
    }
    if (isConnected) return 'LIVE TELEMETRY';
    if (isConnecting) return 'CONNECTING';
    return 'NOT CONNECTED';
  }

  TelemetryState copyWith({
    bool? isConnected,
    bool? isConnecting,
    String? connectionError,
    bool clearConnectionError = false,
    String? activeUrl,
    DateTime? lastMessageAt,
    bool? isStale,
    String? measurementValidity,
    bool? imuClipped,
    GaitMetrics? metrics,
    int? datasetCount,
    String? datasetStatus,
  }) {
    return TelemetryState(
      isConnected: isConnected ?? this.isConnected,
      isConnecting: isConnecting ?? this.isConnecting,
      connectionError: clearConnectionError
          ? null
          : (connectionError ?? this.connectionError),
      activeUrl: activeUrl ?? this.activeUrl,
      lastMessageAt: lastMessageAt ?? this.lastMessageAt,
      isStale: isStale ?? this.isStale,
      measurementValidity: measurementValidity ?? this.measurementValidity,
      imuClipped: imuClipped ?? this.imuClipped,
      metrics: metrics ?? this.metrics,
      datasetCount: datasetCount ?? this.datasetCount,
      datasetStatus: datasetStatus ?? this.datasetStatus,
    );
  }
}
