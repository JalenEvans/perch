import 'host_env.dart';

/// The adb perch runs: the first of these whose file exists (asked through
/// [fileExists] only; nothing else touches the disk), else the bare `adb`
/// of the PATH:
///   1. `<ANDROID_HOME>/platform-tools/adb`
///   2. `<ANDROID_SDK_ROOT>/platform-tools/adb`
///   3. the default SDK of the OS: macOS `$HOME/Library/Android/sdk`, Linux
///      `$HOME/Android/Sdk`, Windows `%LOCALAPPDATA%\Android\Sdk`
///
/// On Windows the file is `adb.exe` and the paths use `\`; environment names
/// are matched as the host does ([envValue]). Empty variables are ignored,
/// and a trailing separator on a variable is dropped.
String resolveAdbExecutable({
  required Map<String, String> environment,
  required String operatingSystem,
  required bool Function(String path) fileExists,
}) {
  final windows = operatingSystem == 'windows';
  final sep = windows ? r'\' : '/';
  String? variable(String name) {
    final value = envValue(environment, name, operatingSystem: operatingSystem);
    if (value == null) return null;
    final trimmed = value.replaceFirst(RegExp(r'[/\\]+$'), '');
    return trimmed.isEmpty ? value : trimmed;
  }

  final sdks = <String?>[
    variable('ANDROID_HOME'),
    variable('ANDROID_SDK_ROOT'),
  ];
  if (windows) {
    final local = variable('LOCALAPPDATA');
    sdks.add(local == null ? null : '$local\\Android\\Sdk');
  } else {
    final home = variable('HOME');
    if (home != null) {
      sdks.add(
        operatingSystem == 'macos'
            ? '$home/Library/Android/sdk'
            : '$home/Android/Sdk',
      );
    }
  }

  final file = windows ? 'adb.exe' : 'adb';
  for (final sdk in sdks) {
    if (sdk == null) continue;
    final adb = '$sdk${sep}platform-tools$sep$file';
    if (fileExists(adb)) return adb;
  }
  return 'adb';
}
