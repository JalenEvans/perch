import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// A held `<cacheRoot>/.lock`. Call [release] when done.
///
/// While held, a heartbeat rewrites the lock's `heartbeatAt` every
/// heartbeat interval, so waiters can tell a live (if slow) build from a
/// crashed one.
///
/// The lock is "ours" while the file holds our `pid` AND `startedAt` (its
/// `heartbeatAt` may differ). Once it doesn't (taken over, replaced with
/// anything else, or deleted) the lock is lost: the heartbeat stops without
/// writing, [isOwned] is false, and [release] leaves the file alone.
class CacheLock {
  CacheLock._(
    this._file, {
    required this.pid,
    required this.startedAt,
    required DateTime Function() clock,
    required Duration heartbeatInterval,
    void Function(String path, String content)? writer,
  })  : _clock = clock,
        _writer = writer ?? _writeFlushed {
    _file.writeAsStringSync(_encode(startedAt), flush: true);
    _heartbeat = Timer.periodic(heartbeatInterval, (_) => _beat());
  }

  static void _writeFlushed(String path, String content) =>
      File(path).writeAsStringSync(content, flush: true);

  /// How many writes one heartbeat tries before giving up.
  static const int _heartbeatTries = 3;

  final void Function(String path, String content) _writer;

  final File _file;

  /// This perch's pid, as recorded in the lock.
  final int pid;

  /// When this perch took the lock; it never changes.
  final DateTime startedAt;

  final DateTime Function() _clock;
  Timer? _heartbeat;
  bool _lost = false;

  String _encode(DateTime heartbeatAt) => jsonEncode(<String, Object?>{
        'pid': pid,
        'startedAt': startedAt.toUtc().toIso8601String(),
        'heartbeatAt': heartbeatAt.toUtc().toIso8601String(),
      });

  /// Whether the lock file still holds our pid and startedAt. Once false it
  /// stays false (a lost lock is never reclaimed). Never throws.
  bool get isOwned {
    if (_lost) return false;
    try {
      final holder = _parse(_file.readAsStringSync());
      if (holder != null &&
          holder.pid == pid &&
          holder.startedAt.isAtSameMomentAs(startedAt)) {
        return true;
      }
    } on FileSystemException {
      // Deleted or unreadable: not ours any more.
    }
    _lost = true;
    _stop();
    return false;
  }

  /// Rewrites `heartbeatAt` while the lock is ours; once it isn't, stops
  /// without writing (never overwriting or recreating someone else's lock).
  ///
  /// A failed write (on Windows another process may be reading the file for
  /// a moment) is retried at once, up to [_heartbeatTries] tries per
  /// heartbeat. When all fail, the heartbeat stops for good: the lock is
  /// still ours, it just goes stale like a crashed holder's.
  void _beat() {
    if (!isOwned) return;
    for (var tries = 0; tries < _heartbeatTries; tries++) {
      try {
        _writer(_file.path, _encode(_clock()));
        return;
      } on FileSystemException {
        // Retried below, while tries are left.
      }
    }
    _stop();
  }

  void _stop() {
    _heartbeat?.cancel();
    _heartbeat = null;
  }

  /// Stops the heartbeat, then removes the lock only if it is still ours (it
  /// may have been taken over, replaced or deleted meanwhile). Never throws.
  void release() {
    _stop();
    if (!isOwned) return;
    try {
      _file.deleteSync();
    } on FileSystemException {
      // Nothing more we can do; a leftover lock goes stale eventually.
    }
  }
}

/// Who holds a lock, read back from its file.
class _Holder {
  const _Holder(this.pid, this.startedAt, this.heartbeatAt);

  final int pid;
  final DateTime startedAt;
  final DateTime heartbeatAt;
}

/// Parses a lock file; null unless it is
/// `{"pid": int, "startedAt": iso, "heartbeatAt": iso}`.
_Holder? _parse(String text) {
  try {
    final json = jsonDecode(text);
    if (json is! Map) return null;
    final pid = json['pid'];
    final startedAt = json['startedAt'];
    final heartbeatAt = json['heartbeatAt'];
    if (pid is! int || startedAt is! String || heartbeatAt is! String) {
      return null;
    }
    final started = DateTime.tryParse(startedAt);
    final beat = DateTime.tryParse(heartbeatAt);
    if (started == null || beat == null) return null;
    return _Holder(pid, started, beat);
  } on FormatException {
    return null;
  }
}

/// Takes the shell cache's lock at `<cacheRoot>/.lock`, so two perch
/// processes never build into the same cache at once.
///
/// The lock file is created exclusively and holds `{pid, startedAt,
/// heartbeatAt}`; the holder refreshes `heartbeatAt` every
/// [heartbeatInterval]. While someone else holds a live lock, waits
/// [pollInterval] between attempts. A lock is stale, and taken over, when
/// its `heartbeatAt` is more than [staleAfter] old; an unparseable lock
/// (e.g. one being written right now) only when the file itself hasn't
/// been modified for [staleAfter]. All times come from [clock]. Returns
/// null after writing a message to [err] if the lock is still held after
/// [timeout]. Heartbeats write through [writer] (default: a flushed write;
/// the first write that takes the lock doesn't use it). Also returns null,
/// silently, as soon as [cancelled] says so
/// while waiting (the caller reports the cancellation); a held lock is
/// never touched then.
Future<CacheLock?> acquireCacheLock({
  required String cacheRoot,
  required int pid,
  required DateTime Function() clock,
  required Duration pollInterval,
  required Duration timeout,
  required Duration heartbeatInterval,
  required Duration staleAfter,
  required StringSink err,
  bool Function()? cancelled,
  void Function(String path, String content)? writer,
}) async {
  final file = File('$cacheRoot/.lock');
  final waitStarted = clock();
  _Holder? lastHolder;
  // Create failures while no lock file exists: the cache isn't writable
  // (one alone can be a lock released mid-attempt).
  var unexplained = 0;

  while (true) {
    var created = false;
    try {
      Directory(cacheRoot).createSync(recursive: true);
      file.createSync(exclusive: true);
      created = true;
      return CacheLock._(
        file,
        pid: pid,
        startedAt: clock(),
        clock: clock,
        heartbeatInterval: heartbeatInterval,
        writer: writer,
      );
    } on FileSystemException catch (e) {
      if (created) {
        // We made the file but couldn't write it: don't leave it behind.
        try {
          file.deleteSync();
        } on FileSystemException {
          // It goes stale by mtime.
        }
        err.writeln('Could not write the cache lock ${file.path}: '
            '${e.osError?.message ?? e.message}.');
        return null;
      }
      if (!file.existsSync() && ++unexplained >= 2) {
        err.writeln('Could not create the cache lock ${file.path}: '
            '${e.osError?.message ?? e.message}.');
        return null;
      }
      // Otherwise it's held by someone: look at it below.
    }

    final now = clock();
    String? text;
    DateTime? modified;
    try {
      text = file.readAsStringSync();
      modified = file.lastModifiedSync();
    } on FileSystemException {
      text = null; // Released between our attempt and this read: retry.
    }
    if (text != null && modified != null) {
      unexplained = 0;
      final holder = _parse(text);
      final stale = holder == null
          ? now.difference(modified) > staleAfter
          : now.difference(holder.heartbeatAt) > staleAfter;
      if (stale) {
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
      } else if (holder != null) {
        lastHolder = holder;
      }
    }

    if (now.difference(waitStarted) >= timeout) {
      final who = lastHolder == null
          ? ''
          : ' (pid ${lastHolder.pid}, building since '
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
    if (cancelled != null && cancelled()) return null;
    await Future<void>.delayed(pollInterval);
    if (cancelled != null && cancelled()) return null;
  }
}
