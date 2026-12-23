/// What the insole firmware says about a telemetry frame.
///
/// Until an insole has been tared it keeps streaming frames, but every
/// channel is 0 and `"validity"` is `"calibrating"` or `"uncalibrated"`.
/// Those zeros are not zero-load readings: stored as live samples they look
/// like a foot that is not loading the insole, and the app's own tare would
/// finish on them. Frames from firmware that sends no `"validity"` field
/// (builds before 3 Nov 2026) are taken as measurements, as they always were.
library;

/// The `validity` the frame reports, or `''` when it carries none.
String frameValidity(Map<String, dynamic> frame) {
  final validity = frame['validity'];
  if (validity == null) return '';
  return validity is String && validity.isNotEmpty ? validity : 'unknown';
}

/// True if the frame is a measurement: it has no `validity` field, or the
/// field says `"valid"`. Anything else (`"calibrating"`, `"uncalibrated"`, a
/// value this app does not know) is not.
bool isMeasurementFrame(Map<String, dynamic> frame) {
  final validity = frame['validity'];
  return validity == null || validity == 'valid';
}
