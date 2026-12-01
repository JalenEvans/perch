/// The banner the Dart VM prints when its service starts. The Flutter tool
/// scrapes this exact text to find the VM service URL.
const String vmServiceBanner = 'The Dart VM service is listening on';

final RegExp _vmServiceLine = RegExp(
  '${RegExp.escape(vmServiceBanner)} (https?://\\S+)',
);

/// Returns the VM service URL from a log [line], or null if [line] has none.
///
/// Accepts the banner anywhere in the line, so logcat prefixes such as
/// `I/flutter ( 1234): ` are fine.
Uri? parseVmServiceLine(String line) {
  final match = _vmServiceLine.firstMatch(line);
  if (match == null) return null;
  return Uri.tryParse(match.group(1)!);
}
