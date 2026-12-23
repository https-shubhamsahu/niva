import 'package:flutter_test/flutter_test.dart';
import 'package:niva/core/models/frame_validity.dart';
import 'package:niva/core/providers/telemetry_state.dart';

/// PR #8 review M2: an insole that has not been tared streams all-zero frames
/// marked "calibrating" or "uncalibrated". They must not be processed or
/// stored as zero-load readings, and the app must say what the firmware says.
///
/// NOTE: written on 24 Nov 2026 but NOT RUN: `flutter test` is blocked in the
/// session that wrote it. Run `flutter test test/frame_validity_test.dart`
/// as the first check.
void main() {
  Map<String, dynamic> frame([Object? validity = _absent]) => {
    'deviceTimestampMs': 1234,
    'heel': 0,
    'inner': 0,
    'outer': 0,
    'toe': 0,
    if (!identical(validity, _absent)) 'validity': validity,
  };

  group('isMeasurementFrame', () {
    test('a frame the firmware calls valid is a measurement', () {
      expect(isMeasurementFrame(frame('valid')), isTrue);
    });

    test(
      'a frame without validity (firmware before 3 Nov) is a measurement',
      () {
        expect(isMeasurementFrame(frame()), isTrue);
      },
    );

    test('calibrating and uncalibrated frames are not measurements', () {
      expect(isMeasurementFrame(frame('calibrating')), isFalse);
      expect(isMeasurementFrame(frame('uncalibrated')), isFalse);
    });

    test('a validity this app does not know is not a measurement', () {
      expect(isMeasurementFrame(frame('something-new')), isFalse);
      expect(isMeasurementFrame(frame(1)), isFalse);
      expect(isMeasurementFrame(frame('')), isFalse);
    });
  });

  group('frameValidity', () {
    test('returns the firmware text, or empty when there is none', () {
      expect(frameValidity(frame('uncalibrated')), 'uncalibrated');
      expect(frameValidity(frame()), '');
      expect(frameValidity(frame(1)), 'unknown');
      expect(frameValidity(frame('')), 'unknown');
    });
  });

  group('TelemetryState', () {
    test('a connected insole that is not tared is not live and says why', () {
      final state = TelemetryState.initial().copyWith(
        isConnected: true,
        deviceValidity: 'uncalibrated',
      );
      expect(state.isMeasuring, isFalse);
      expect(state.isLive, isFalse);
      expect(state.linkLabel, 'INSOLE UNCALIBRATED: NOT MEASURING');
    });

    test('a valid insole, or one that reports nothing, is live', () {
      final connected = TelemetryState.initial().copyWith(isConnected: true);
      expect(connected.isLive, isTrue);
      expect(connected.linkLabel, 'LIVE TELEMETRY');
      expect(connected.copyWith(deviceValidity: 'valid').isLive, isTrue);
    });

    test('a silent link is stale whatever the insole last said', () {
      final state = TelemetryState.initial().copyWith(
        isConnected: true,
        isStale: true,
        deviceValidity: 'uncalibrated',
      );
      expect(state.isLive, isFalse);
      expect(state.linkLabel, startsWith('STALE'));
    });

    test('the simulator is live whatever the firmware state was', () {
      final state = TelemetryState.initial().copyWith(
        isSimulating: true,
        deviceValidity: 'uncalibrated',
      );
      expect(state.isLive, isTrue);
      expect(state.linkLabel, 'SIMULATED DATA');
    });
  });
}

const Object _absent = Object();
