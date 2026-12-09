import 'shell_version.dart';

/// A phone as perch names it to people: `<model> (<appId>, project|generic
/// shell, seen <age>)`, leaving out what is unknown (the kind comes from the
/// `-p`/`-t` end of [shellVersionName]); the bare [model] when there is
/// nothing to add. The age (by [now]): `just now` under a minute, then
/// `N min ago`, `N h ago` under a day, else `N d ago`.
String deviceLabel({
  required String model,
  required String shellVersionName,
  String? appId,
  DateTime? lastSeen,
  required DateTime now,
}) {
  final kind = parseProjectBuildId(shellVersionName) != null
      ? 'project shell'
      : parseShellBuildId(shellVersionName) != null
          ? 'generic shell'
          : null;
  final parts = <String>[
    if (appId != null) appId,
    if (kind != null) kind,
    if (lastSeen != null) 'seen ${_age(now.difference(lastSeen))}',
  ];
  if (appId == null && kind == null) return model;
  return '$model (${parts.join(', ')})';
}

String _age(Duration age) {
  if (age < const Duration(minutes: 1)) return 'just now';
  if (age < const Duration(hours: 1)) return '${age.inMinutes} min ago';
  if (age < const Duration(days: 1)) return '${age.inHours} h ago';
  return '${age.inDays} d ago';
}
