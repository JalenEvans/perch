import 'dart:io';

/// Helpers for tests that behave differently on a Windows host.
///
/// CI runs this suite on macOS, Linux and Windows. A test that needs POSIX
/// behaviour (symlinks, chmod, `/etc/hosts`, POSIX ownership) is skipped on
/// Windows WITH A REASON, through these named skips, so a skipped test always
/// says why in the report.
final bool isWindowsHost = Platform.isWindows;

/// [path] with every `\` turned into `/`, for comparing a real temp path with
/// a path the library normalizes to `/`.
String posix(String path) => path.replaceAll(r'\', '/');

/// A `skip:` value for tests that cannot run on Windows: the [reason] there,
/// false elsewhere.
Object windowsSkip(String reason) => isWindowsHost ? reason : false;

/// For tests that create symbolic links (Windows needs Developer Mode or an
/// elevated shell for that, and links behave differently).
final Object symlinkSkip = windowsSkip(
  'symbolic links need Developer Mode or admin rights on Windows',
);

/// For tests that rely on POSIX file modes (`chmod`).
final Object chmodSkip = windowsSkip('POSIX file modes (chmod) do not apply');

/// For tests that rely on files owned by another user (`/etc/hosts`).
final Object ownershipSkip = windowsSkip('needs POSIX file ownership rules');
