import 'dart:convert';
import 'dart:io';

/// A lock older than this is assumed to belong to a crashed or killed perch.
/// A real shell build takes minutes, not half an hour.
const Duration _staleAfter = Duration(minutes: 30);

/// A held `<cacheRoot>/.lock`. Call [release] when done.
class CacheLock {
  CacheLock._(this._file, this._content);

  final File _file;
  final String _content;

  /// Removes the lock, but only if it is still ours (it may have been taken
  /// over as stale meanwhile). Never throws.
  void release() {
    try {
      if (_file.existsSync() && _file.readAsStringSync() == _content) {
        _file.deleteSync();
      }
    } on FileSystemException {
      // Nothing more we can do; a leftover lock goes stale eventually.
    }
  }
}

/// Who holds a lock, read back from its file.
class _Holder {
  const _Holder(this.pid, this.startedAt);

  final int pid;
  final DateTime startedAt;
}

/// Parses a lock file; null if it isn't `{"pid": int, "startedAt": iso}`.
_Holder? _parse(String text) {
  try {
    final json = jsonDecode(text);
    if (json is! Map) return null;
    final pid = json['pid'];
    final startedAt = json['startedAt'];
    if (pid is! int || startedAt is! String) return null;
    final time = DateTime.tryParse(startedAt);
    return time == null ? null : _Holder(pid, time);
  } on FormatException {
    return null;
  }
}

/// Takes the shell cache's lock at `<cacheRoot>/.lock`, so two perch
/// processes never build into the same cache at once.
///
/// The lock file is created exclusively and holds `{pid, startedAt}`. While
/// another perch holds a fresh lock, waits [pollInterval] between attempts.
/// A lock that is older than 30 minutes or unreadable is taken over. All
/// times come from [clock]. Returns null after writing a message to [err]
/// if the lock is still held after [timeout].
Future<CacheLock?> acquireCacheLock({
  required String cacheRoot,
  required int pid,
  required DateTime Function() clock,
  required Duration pollInterval,
  required Duration timeout,
  required StringSink err,
}) async {
  final file = File('$cacheRoot/.lock');
  final waitStarted = clock();
  _Holder? lastHolder;
  // Create failures while no lock file exists: the cache isn't writable
  // (one alone can be a lock released mid-attempt).
  var unexplained = 0;

  while (true) {
    try {
      Directory(cacheRoot).createSync(recursive: true);
      file.createSync(exclusive: true);
      final content = jsonEncode(<String, Object?>{
        'pid': pid,
        'startedAt': clock().toUtc().toIso8601String(),
      });
      file.writeAsStringSync(content, flush: true);
      return CacheLock._(file, content);
    } on FileSystemException catch (e) {
      if (!file.existsSync() && ++unexplained >= 2) {
        err.writeln('Could not create the cache lock ${file.path}: '
            '${e.osError?.message ?? e.message}.');
        return null;
      }
      // Otherwise it's held by someone: look at it below.
    }

    final now = clock();
    String? text;
    try {
      text = file.readAsStringSync();
    } on FileSystemException {
      text = null; // Released between our attempt and this read: retry.
    }
    if (text != null) {
      unexplained = 0;
      final holder = _parse(text);
      if (holder == null || now.difference(holder.startedAt) > _staleAfter) {
        // Crashed or killed holder: take over. Only delete the exact lock we
        // judged stale, in case it was replaced meanwhile; if we couldn't
        // delete it, wait like for any other lock.
        var removed = false;
        try {
          if (file.readAsStringSync() == text) {
            file.deleteSync();
            removed = true;
          }
        } on FileSystemException {
          // Gone already or not deletable.
        }
        if (removed) continue;
      } else {
        lastHolder = holder;
      }
    }

    if (now.difference(waitStarted) >= timeout) {
      final who = lastHolder == null
          ? ''
          : ' (pid ${lastHolder.pid}, started '
              '${lastHolder.startedAt.toUtc().toIso8601String()})';
      err
        ..writeln(
          'Timed out waiting for another perch shell build to finish$who.',
        )
        ..writeln(
          'If no other perch is building, delete ${file.path} and retry.',
        );
      return null;
    }
    await Future<void>.delayed(pollInterval);
  }
}
