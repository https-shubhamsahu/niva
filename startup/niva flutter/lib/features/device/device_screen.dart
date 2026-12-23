import 'package:flutter/material.dart';
import '../../shared/widgets/app_haptics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/providers/app_providers.dart';
import '../../shared/widgets/connection_badge.dart';
import '../../shared/widgets/rounded_card.dart';
import '../../theme/app_theme.dart';

/// "Device" tab - ESP32 connection settings, dataset export/upload, and
/// session metadata. Consolidates the WebSocket config section, dataset
/// controls, and session/trial fields from `DeviceSettings.tsx` and
/// `MainDashboard.tsx`. The web app's pin-matrix / hardware-log /
/// troubleshooting-matrix reference sections were left out of the mobile
/// UI on purpose - they're firmware documentation, better served by the
/// README than by on-device screens - see BETTERMENTS.md.
/// Validates a WebSocket endpoint typed into the ESP32 card: non-empty (when
/// [required], i.e. the primary wsUrl field - the relay field is optional),
/// a parseable URI, and a `ws`/`wss` scheme. Catching this inline means a
/// clearly-malformed URL never reaches [Esp32SocketService.connect] at all,
/// saving a doomed connect attempt and its backoff cycle.
String? _validateWsUrl(String value, {required bool required}) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) {
    return required ? 'Required' : null;
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme) return 'Enter a valid URL';
  if (uri.scheme != 'ws' && uri.scheme != 'wss') {
    return 'Must start with ws:// or wss://';
  }
  return null;
}

class DeviceScreen extends ConsumerStatefulWidget {
  const DeviceScreen({super.key});

  @override
  ConsumerState<DeviceScreen> createState() => _DeviceScreenState();
}

class _DeviceScreenState extends ConsumerState<DeviceScreen> {
  late final TextEditingController _wsUrlController;
  late final TextEditingController _relayUrlController;
  late final TextEditingController _sessionIdController;
  late final TextEditingController _trialIdController;
  late final TextEditingController _uploadUrlController;
  late final TextEditingController _uploadTokenController;

  bool _isUploading = false;
  String? _uploadMessage;
  String? _wsUrlError;
  String? _relayUrlError;
  late bool _orientationDismissed;

  @override
  void initState() {
    super.initState();
    final settings = ref.read(settingsRepositoryProvider);
    _wsUrlController = TextEditingController(text: settings.wsUrl);
    _relayUrlController = TextEditingController(text: settings.relayUrl);
    _sessionIdController = TextEditingController(text: settings.sessionId);
    _trialIdController = TextEditingController(text: settings.trialId);
    _uploadUrlController = TextEditingController(text: settings.uploadUrl);
    _uploadTokenController = TextEditingController(text: settings.uploadToken);
    _orientationDismissed = settings.deviceOrientationDismissed;
  }

  @override
  void dispose() {
    _wsUrlController.dispose();
    _relayUrlController.dispose();
    _sessionIdController.dispose();
    _trialIdController.dispose();
    _uploadUrlController.dispose();
    _uploadTokenController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = ref.watch(telemetryControllerProvider);
    final controller = ref.read(telemetryControllerProvider.notifier);
    final settings = ref.read(settingsRepositoryProvider);
    final repository = ref.read(telemetryRepositoryProvider);
    final uploadService = ref.read(researchUploadServiceProvider);

    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
        children: [
          Text('Device', style: theme.textTheme.headlineMedium),
          const SizedBox(height: 6),
          ConnectionBadge(isLive: state.isLive, label: state.linkLabel),
          const SizedBox(height: 20),
          if (!_orientationDismissed) ...[
            _OrientationCard(
              onDismiss: () {
                settings.dismissDeviceOrientation();
                setState(() => _orientationDismissed = true);
              },
            ),
            const SizedBox(height: 16),
          ],
          RoundedCard(
            radius: 26,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('ESP32 WEBSOCKET STREAM',
                    style: theme.textTheme.labelSmall),
                const SizedBox(height: 12),
                _LabeledField(
                  label: 'Endpoint (ws:// or wss://)',
                  controller: _wsUrlController,
                  hint: 'ws://192.168.4.1:81',
                  errorText: _wsUrlError,
                  onSubmitted: (value) {
                    final error = _validateWsUrl(value, required: true);
                    setState(() => _wsUrlError = error);
                    if (error == null) settings.setWsUrl(value);
                  },
                ),
                const SizedBox(height: 12),
                _LabeledField(
                  label: 'Relay endpoint (optional, wss://)',
                  controller: _relayUrlController,
                  hint: 'wss://your-relay.example/ws',
                  errorText: _relayUrlError,
                  onSubmitted: (value) {
                    final error = _validateWsUrl(value, required: false);
                    setState(() => _relayUrlError = error);
                    if (error == null) settings.setRelayUrl(value);
                  },
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: state.isConnecting
                            ? null
                            : () {
                                AppHaptics.selectionClick(context);
                                if (state.isConnected) {
                                  controller.disconnectLive();
                                  return;
                                }
                                final wsError = _validateWsUrl(
                                    _wsUrlController.text,
                                    required: true);
                                final relayError = _validateWsUrl(
                                    _relayUrlController.text,
                                    required: false);
                                setState(() {
                                  _wsUrlError = wsError;
                                  _relayUrlError = relayError;
                                });
                                if (wsError != null || relayError != null) {
                                  return;
                                }
                                settings.setWsUrl(_wsUrlController.text);
                                settings.setRelayUrl(_relayUrlController.text);
                                controller.connectLive();
                              },
                        style: FilledButton.styleFrom(
                          backgroundColor: state.isConnected
                              ? AppColors.danger
                              : AppColors.brand,
                        ),
                        icon: state.isConnecting
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: Colors.white),
                              )
                            : Icon(state.isConnected
                                ? Icons.link_off_rounded
                                : Icons.link_rounded),
                        label: Text(
                          state.isConnecting
                              ? 'Connecting...'
                              : (state.isConnected ? 'Disconnect' : 'Connect'),
                        ),
                      ),
                    ),
                  ],
                ),
                if (state.isConnected) ...[
                  const SizedBox(height: 10),
                  _ConnectionStatusRow(
                      activeUrl: state.activeUrl,
                      lastMessageAt: state.lastMessageAt,
                      isStale: state.isStale),
                  const SizedBox(height: 6),
                  Text(
                    state.isStale
                        ? 'Instrument validity: unknown while no data arrives.'
                        : state.isMeasurementValid
                            ? (state.imuClipped
                                ? 'Instrument valid; IMU clipping is flagged in this frame.'
                                : 'Instrument validity: valid')
                            : 'Instrument validity: ${state.measurementValidity}. Tare unloaded before recording.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color:
                          state.isLive ? AppColors.success : AppColors.warning,
                    ),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: () async {
                      AppHaptics.selectionClick(context);
                      try {
                        await controller.tareLive();
                      } on StateError {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                                content: Text(
                                    'Connect to the insole before starting a tare.')),
                          );
                        }
                      }
                    },
                    icon: const Icon(Icons.tune_rounded, size: 18),
                    label: const Text('Tare unloaded insole'),
                  ),
                ],
                if (state.connectionError != null) ...[
                  const SizedBox(height: 10),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              state.connectionError!,
                              style: theme.textTheme.bodyMedium
                                  ?.copyWith(color: AppColors.danger),
                            ),
                            const SizedBox(height: 4),
                            // The socket schedules an automatic reconnect any
                            // time it isn't manually disconnected - which is
                            // always true here, since a manual disconnect
                            // clears connectionError instead of leaving it
                            // set. Surfacing that explicitly so a user isn't
                            // left guessing whether anything is happening
                            // during the backoff wait.
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const _SpinningIcon(),
                                const SizedBox(width: 6),
                                Text(
                                  'Auto-retrying with backoff…',
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontSize: 12,
                                    color: theme.textTheme.labelSmall?.color,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: () {
                          AppHaptics.selectionClick(context);
                          controller.connectLive();
                        },
                        child: const Text('Retry now'),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),
          RoundedCard(
            radius: 26,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('ESP32 BLUETOOTH', style: theme.textTheme.labelSmall),
                const SizedBox(height: 8),
                Text(
                  'Connect directly to the nearby Niva Insole. This uses the same telemetry and validity contract as Wi-Fi.',
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 14),
                FilledButton.icon(
                  onPressed: state.isConnecting
                      ? null
                      : () {
                          AppHaptics.selectionClick(context);
                          if (state.isConnected) {
                            controller.disconnectLive();
                          } else {
                            controller.connectBle();
                          }
                        },
                  icon: Icon(state.isConnected
                      ? Icons.bluetooth_disabled_rounded
                      : Icons.bluetooth_searching_rounded),
                  label: Text(
                      state.isConnected ? 'Disconnect' : 'Find Niva Insole'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          RoundedCard(
            radius: 26,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('SESSION METADATA', style: theme.textTheme.labelSmall),
                const SizedBox(height: 12),
                _LabeledField(
                  label: 'Session ID',
                  controller: _sessionIdController,
                  hint: 'session-2026-07-22',
                  onSubmitted: (value) => settings.setSessionId(value),
                ),
                const SizedBox(height: 12),
                _LabeledField(
                  label: 'Trial ID',
                  controller: _trialIdController,
                  hint: 'trial-001',
                  onSubmitted: (value) => settings.setTrialId(value),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          RoundedCard(
            radius: 26,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('RESEARCH DATASET', style: theme.textTheme.labelSmall),
                const SizedBox(height: 10),
                Text(
                  '${state.datasetCount} samples stored on-device · ${state.datasetStatus}',
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () async {
                        final file = await repository.exportCsvToFile();
                        await Share.shareXFiles([XFile(file.path)],
                            text: 'Niva dataset export');
                      },
                      icon: const Icon(Icons.ios_share_rounded, size: 18),
                      label: const Text('Export CSV'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () async {
                        final confirmed = await _confirmClear(context);
                        if (confirmed == true) {
                          await controller.clearDataset();
                        }
                      },
                      icon: const Icon(Icons.delete_outline_rounded, size: 18),
                      label: const Text('Clear'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          RoundedCard(
            radius: 26,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('BACKEND UPLOAD', style: theme.textTheme.labelSmall),
                const SizedBox(height: 12),
                _LabeledField(
                  label: 'Upload endpoint',
                  controller: _uploadUrlController,
                  hint: 'https://your-api.example.com/upload',
                  onSubmitted: (value) => settings.setUploadUrl(value),
                ),
                const SizedBox(height: 12),
                _LabeledField(
                  label: 'Bearer token (optional)',
                  controller: _uploadTokenController,
                  hint: '',
                  onSubmitted: (value) => settings.setUploadToken(value),
                  obscureText: true,
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: _isUploading
                      ? null
                      : () async {
                          settings.setUploadUrl(_uploadUrlController.text);
                          settings.setUploadToken(_uploadTokenController.text);
                          setState(() {
                            _isUploading = true;
                            _uploadMessage = null;
                          });
                          try {
                            final csv = repository.exportCsv();
                            final result = await uploadService.uploadCsv(
                              csvContent: csv,
                              sampleCount: repository.sampleCount,
                            );
                            setState(() => _uploadMessage = result.message);
                          } catch (e) {
                            setState(() => _uploadMessage = e.toString());
                          } finally {
                            setState(() => _isUploading = false);
                          }
                        },
                  icon: _isUploading
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.cloud_upload_rounded),
                  label: Text(_isUploading ? 'Uploading...' : 'Upload dataset'),
                ),
                if (_uploadMessage != null) ...[
                  const SizedBox(height: 10),
                  Text(_uploadMessage!, style: theme.textTheme.bodyMedium),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<bool?> _confirmClear(BuildContext context) {
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear dataset?'),
        content: const Text(
            'This permanently deletes every sample stored on this device.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child:
                const Text('Clear', style: TextStyle(color: AppColors.danger)),
          ),
        ],
      ),
    );
  }
}

/// Small continuously-rotating icon used next to "Auto-retrying..." so the
/// backoff wait reads as active rather than stuck.
class _SpinningIcon extends StatefulWidget {
  const _SpinningIcon();

  @override
  State<_SpinningIcon> createState() => _SpinningIconState();
}

class _SpinningIconState extends State<_SpinningIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller =
        AnimationController(vsync: this, duration: const Duration(seconds: 2))
          ..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RotationTransition(
      turns: _controller,
      child: Icon(Icons.autorenew_rounded,
          size: 12, color: Theme.of(context).textTheme.labelSmall?.color),
    );
  }
}

/// First-run orientation - explains connecting and taring before the user
/// hits Connect, without a multi-step wizard. Dismissible, persisted via
/// [SettingsRepository.dismissDeviceOrientation] so it only shows once.
class _OrientationCard extends StatelessWidget {
  final VoidCallback onDismiss;
  const _OrientationCard({required this.onDismiss});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return RoundedCard(
      radius: 22,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.info_outline_rounded,
                  size: 18, color: AppColors.brand),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'BEFORE YOU CONNECT',
                  style: theme.textTheme.labelSmall
                      ?.copyWith(color: AppColors.brand),
                ),
              ),
              GestureDetector(
                onTap: () {
                  AppHaptics.selectionClick(context);
                  onDismiss();
                },
                child: Icon(Icons.close_rounded,
                    size: 18, color: theme.textTheme.labelSmall?.color),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            'Connect to the Niva insole over Bluetooth or Wi-Fi, then tare it while '
            'nothing is pressing on it. The app only uses frames the insole marks '
            'valid, and every number on the Today tab comes from the insole itself.',
            style: theme.textTheme.bodyMedium,
          ),
        ],
      ),
    );
  }
}

/// Shows the currently-dialed endpoint and when data last arrived. Uses
/// absolute wall-clock time rather than a relative "Xs ago" label so this
/// stays pure data formatting - no periodic-rebuild timer needed on what's
/// otherwise a static settings screen.
class _ConnectionStatusRow extends StatelessWidget {
  final String activeUrl;
  final DateTime? lastMessageAt;
  final bool isStale;

  const _ConnectionStatusRow(
      {required this.activeUrl,
      required this.lastMessageAt,
      required this.isStale});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall
        ?.copyWith(color: theme.textTheme.labelSmall?.color);
    final lastUpdateText = lastMessageAt == null
        ? 'No data yet'
        : 'Last update: ${_formatTime(lastMessageAt!)}'
            '${isStale ? ' (stale: no data for over 2 s)' : ''}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Connected to $activeUrl', style: style),
        Text(lastUpdateText, style: style),
      ],
    );
  }

  String _formatTime(DateTime time) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }
}

class _LabeledField extends StatelessWidget {
  final String label;
  final TextEditingController controller;
  final String hint;
  final ValueChanged<String> onSubmitted;
  final bool obscureText;
  final String? errorText;

  const _LabeledField({
    required this.label,
    required this.controller,
    required this.hint,
    required this.onSubmitted,
    this.obscureText = false,
    this.errorText,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: theme.textTheme.labelSmall),
        const SizedBox(height: 6),
        TextField(
          controller: controller,
          obscureText: obscureText,
          onSubmitted: onSubmitted,
          onTapOutside: (_) => onSubmitted(controller.text),
          decoration: InputDecoration(
            hintText: hint,
            errorText: errorText,
            isDense: true,
            filled: true,
            fillColor: theme.brightness == Brightness.dark
                ? const Color(0xFF2C2C2E)
                : const Color(0xFFF2F2F7),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide.none,
            ),
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          ),
        ),
      ],
    );
  }
}
