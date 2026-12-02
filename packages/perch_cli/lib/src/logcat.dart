// `I/flutter ( 1234): message` (logcat -v brief; the tag may be padded).
final RegExp _brief = RegExp(r'^[VDIWEFA]/flutter\s*\(\s*\d+\): ?(.*)$');

// `12-01 16:43:46.285  5545  5579 I flutter : message` (-v threadtime).
final RegExp _threadtime = RegExp(
  r'^\d\d-\d\d \d\d:\d\d:\d\d\.\d+\s+\d+\s+\d+ [VDIWEFA] flutter\s*: ?(.*)$',
);

/// Returns the message of a logcat [line] logged with the `flutter` tag, or
/// null for any other tag or non-log line.
///
/// Understands the `brief` and `threadtime` formats. Leading spaces in the
/// message are kept; a trailing carriage return is dropped.
String? stripLogcatPrefix(String line) {
  final text = line.endsWith('\r') ? line.substring(0, line.length - 1) : line;
  final match = _brief.firstMatch(text) ?? _threadtime.firstMatch(text);
  return match?.group(1);
}
