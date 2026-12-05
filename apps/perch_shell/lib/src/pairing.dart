/// Pairing codes and connect links, on the phone's side. Pure Dart: the shell
/// cannot import perch_cli. The rules match the CLI's and the Kotlin side's.
library;

/// The 31 unambiguous characters a pairing code is made of (no 0 O 1 I L).
const String kPairingAlphabet = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';

/// A pairing code is this many characters.
const int kPairingCodeLength = 6;

final RegExp _separators = RegExp(r'[ \-]');
final RegExp _hostPattern = RegExp(r'^[A-Za-z0-9.\-]+$');

bool _inAlphabet(String char) => kPairingAlphabet.contains(char);

/// The plain code (`K7MQ3X`) for what the user typed or pasted, or null.
///
/// Trims, ignores spaces and hyphens and upper-cases; the result must be six
/// alphabet characters.
String? normalizePairingCode(String input) {
  final String code = input.trim().replaceAll(_separators, '').toUpperCase();
  if (code.length != kPairingCodeLength) return null;
  for (int i = 0; i < code.length; i++) {
    if (!_inAlphabet(code[i])) return null;
  }
  return code;
}

/// A plain code as shown to the user: `K7M-Q3X` (also fine for a partial one
/// of four or more characters).
String formatPairingCode(String code) =>
    '${code.substring(0, 3)}-${code.substring(3)}';

/// What the code field shows while the user types or pastes.
///
/// Upper case, every character outside the alphabet dropped, at most six
/// characters, and a hyphen after the third when there is a fourth.
String formatCodeInput(String raw) {
  final StringBuffer plain = StringBuffer();
  for (final String char in raw.toUpperCase().split('')) {
    if (_inAlphabet(char) && plain.length < kPairingCodeLength) {
      plain.write(char);
    }
  }
  final String code = plain.toString();
  return code.length > 3 ? formatPairingCode(code) : code;
}

/// Where to connect, and the code to do it with.
class ConnectLink {
  const ConnectLink({
    required this.host,
    required this.port,
    required this.code,
  });

  final String host;
  final int port;

  /// The plain, upper-case code.
  final String code;

  @override
  bool operator ==(Object other) =>
      other is ConnectLink &&
      other.host == host &&
      other.port == port &&
      other.code == code;

  @override
  int get hashCode => Object.hash(host, port, code);

  @override
  String toString() => 'ConnectLink($host:$port, $code)';
}

bool _validPort(int? port) => port != null && port >= 1 && port <= 65535;

/// Parses `perch://connect?host=<h>&port=<p>&code=<c>` or the landing URL
/// `http://<h>:<p>/c/<CODE>`; anything else is null, never an exception.
ConnectLink? parseConnectLink(String text) {
  final Uri? uri = Uri.tryParse(text.trim());
  if (uri == null) return null;
  if (uri.scheme == 'perch') return _fromConnectUri(uri);
  if (uri.scheme == 'http') return _fromLandingUri(uri);
  return null;
}

ConnectLink? _fromConnectUri(Uri uri) {
  if (uri.host != 'connect') return null;
  final Map<String, String> query = uri.queryParameters;
  final String? host = query['host'];
  final String? portText = query['port'];
  final String? codeText = query['code'];
  if (host == null || portText == null || codeText == null) return null;
  final int? port = int.tryParse(portText);
  final String? code = normalizePairingCode(codeText);
  if (!_hostPattern.hasMatch(host) || !_validPort(port) || code == null) {
    return null;
  }
  return ConnectLink(host: host, port: port!, code: code);
}

ConnectLink? _fromLandingUri(Uri uri) {
  if (!uri.hasPort || uri.userInfo.isNotEmpty) return null;
  final String host = uri.host;
  if (!_hostPattern.hasMatch(host) || !_validPort(uri.port)) return null;
  final List<String> segments = uri.pathSegments;
  if (segments.length != 2 || segments[0] != 'c') return null;
  final String? code = normalizePairingCode(segments[1]);
  if (code == null) return null;
  return ConnectLink(host: host, port: uri.port, code: code);
}
