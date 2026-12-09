import 'device_label.dart' show sanitizeForTerminal;

/// Notices when a phone that runs the app goes quiet (the app went to the
/// background, the phone locked or left the Wi-Fi), for `perch serve` and
/// `perch wifi run`: one line per lapse, and how to reattach once.
class QuietPhoneWatch {
  /// Creates a watch; a phone is quiet once not heard from for [freshness].
  QuietPhoneWatch(this.freshness);

  /// How long a running phone may be silent.
  final Duration freshness;

  final Set<Object> _quiet = <Object>{};
  bool _hinted = false;

  /// The lines to print for the phone [key] (named [model]) that last got in
  /// touch at [lastSeen] (null: unknown), at [now]; [running] is whether it
  /// runs the app with a VM service. A phone that is back (or stopped
  /// running) is re-armed silently.
  List<String> check(
    Object key, {
    required String model,
    required bool running,
    required DateTime? lastSeen,
    required DateTime now,
  }) {
    final quiet =
        running && lastSeen != null && now.difference(lastSeen) > freshness;
    if (!quiet) {
      _quiet.remove(key);
      return const <String>[];
    }
    if (!_quiet.add(key)) return const <String>[];
    final lines = <String>[
      // The model is the phone's text.
      '${sanitizeForTerminal(model)} has not been in touch for ${freshness.inSeconds} s: bring the '
          'app to the front (unlock the phone and open it) so it reconnects.',
      // Not `flutter attach`: it would start without the --dart-define
      // values of the run.
      if (!_hinted)
        'If `flutter run` stopped meanwhile, start it again once the app is '
            'back: `flutter run -d perch-wifi` with the same --dart-define '
            'flags.',
    ];
    _hinted = true;
    return lines;
  }
}
