import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'brand.dart';
import 'idle_header.dart';
import 'launcher_client.dart';
import 'lucide.dart';
import 'pairing.dart';
import 'settings_screen.dart';
import 'ui.dart';

/// A page route that fades; used for every screen of the shell.
PageRoute<T> perchRoute<T>(WidgetBuilder builder, {RouteSettings? settings}) {
  return PageRouteBuilder<T>(
    settings: settings,
    transitionDuration: const Duration(milliseconds: 220),
    reverseTransitionDuration: const Duration(milliseconds: 180),
    pageBuilder:
        (BuildContext context, Animation<double> _, Animation<double> __) =>
            builder(context),
    transitionsBuilder: (
      BuildContext context,
      Animation<double> animation,
      Animation<double> _,
      Widget child,
    ) =>
        FadeTransition(opacity: animation, child: child),
  );
}

/// When a project was last used, relative to [now]: `just now`, `5 min ago`,
/// `3 h ago`, `2 d ago`, and from a week on the (UTC) date.
String formatLastUsed(DateTime now, int lastUsedMillis) {
  final int seconds = (now.millisecondsSinceEpoch - lastUsedMillis) ~/ 1000;
  if (seconds < 60) return 'just now';
  final int minutes = seconds ~/ 60;
  if (minutes < 60) return '$minutes min ago';
  final int hours = minutes ~/ 60;
  if (hours < 24) return '$hours h ago';
  final int days = hours ~/ 24;
  if (days < 7) return '$days d ago';
  final DateTime date = DateTime.fromMillisecondsSinceEpoch(
    lastUsedMillis,
    isUtc: true,
  );
  String two(int n) => n.toString().padLeft(2, '0');
  return '${date.year}-${two(date.month)}-${two(date.day)}';
}

/// The lines of an error card for a pairing error code or a plain message.
List<String> errorLines(String error, {required String where}) {
  switch (error) {
    case 'wrong_code':
      return <String>[
        'Wrong code',
        'Check the code on your laptop and try again.',
      ];
    case 'expired':
      return <String>[
        'That code has expired',
        'Run perch serve again to get a new one.',
      ];
    case 'locked':
      return <String>[
        'Too many wrong tries',
        'Wait a minute, then try again.',
      ];
    case 'unreachable':
      return <String>[
        "Can't reach $where",
        'Check that your phone is on the same Wi-Fi',
        'Unlock your phone and keep Perch in front',
      ];
    default:
      return <String>[error];
  }
}

String _messageOf(Object error) {
  if (error is PlatformException) {
    final String? message = error.message;
    return message != null && message.isNotEmpty ? message : error.code;
  }
  return '$error';
}

/// Formats the code field as the user types.
class _CodeFormatter extends TextInputFormatter {
  const _CodeFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final String text = formatCodeInput(newValue.text);
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }
}

/// The home of the shell: the connection header, how to pair, the recent
/// projects and a way to the settings.
class Launcher extends StatefulWidget {
  const Launcher({
    required this.platformLabel,
    this.client,
    this.now,
    super.key,
  });

  /// Human-readable platform name for the idle header.
  final String platformLabel;

  /// The native host's channel; the real one on `dev.perch/launcher` if null.
  final LauncherClient? client;

  /// The clock, for the "last used" labels; [DateTime.now] if null.
  final DateTime Function()? now;

  @override
  State<Launcher> createState() => _LauncherState();
}

class _LauncherState extends State<Launcher> with WidgetsBindingObserver {
  late final LauncherClient _client;
  late final bool _ownsClient;
  final ValueNotifier<LauncherState> _state = ValueNotifier<LauncherState>(
    const LauncherState(),
  );
  final TextEditingController _code = TextEditingController();
  final TextEditingController _host = TextEditingController();
  final TextEditingController _port = TextEditingController(text: '8787');
  final FocusNode _codeFocus = FocusNode();
  final FocusNode _hostFocus = FocusNode();
  final FocusNode _portFocus = FocusNode();
  StreamSubscription<LauncherState>? _statesSub;
  StreamSubscription<String>? _linksSub;

  // What the user typed is never overwritten by a later state.
  bool _hostTouched = false;
  bool _portTouched = false;
  bool _pairing = false;
  String? _handledLink;
  String? _stateError;
  List<String>? _localError;
  RecentProject? _menu;
  final GlobalKey _errorKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _ownsClient = widget.client == null;
    _client = widget.client ?? LauncherClient();
    WidgetsBinding.instance.addObserver(this);
    _statesSub = _client.states.listen(_apply);
    _linksSub = _client.links.listen(_handleLink);
    _refresh();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _statesSub?.cancel();
    _linksSub?.cancel();
    if (_ownsClient) _client.dispose();
    _state.dispose();
    for (final TextEditingController c in <TextEditingController>[
      _code,
      _host,
      _port,
    ]) {
      c.dispose();
    }
    for (final FocusNode f in <FocusNode>[_codeFocus, _hostFocus, _portFocus]) {
      f.dispose();
    }
    super.dispose();
  }

  Future<void> _refresh() async {
    final LauncherState state = await _client.getState();
    if (mounted) _apply(state);
  }

  void _apply(LauncherState state) {
    if (!mounted) return;
    final LauncherServer? server = state.server;
    if (server != null) {
      if (!_hostTouched) _host.text = server.host;
      if (!_portTouched) _port.text = '${server.port}';
    }
    setState(() {
      _state.value = state;
      _stateError = state.lastError;
    });
    final String? link = state.link;
    if (link != null && link != _handledLink) {
      _handledLink = link;
      _handleLink(link);
    }
  }

  void _handleLink(String url) {
    if (!mounted) return;
    final ConnectLink? link = parseConnectLink(url);
    if (link == null) {
      _fail(<String>[
        "That isn't a Perch link",
        'Scan the QR code on your laptop again, or enter the code by hand.',
      ]);
      return;
    }
    _hostTouched = true;
    _portTouched = true;
    _host.text = link.host;
    _port.text = '${link.port}';
    _code.text = formatCodeInput(link.code);
    _pair(link.host, link.port, link.code);
  }

  Future<void> _pair(String host, int port, String code) async {
    setState(() {
      _pairing = true;
      _localError = null;
    });
    final PairResult result = await _client.pair(
      host: host,
      port: port,
      code: code,
    );
    if (!mounted) return;
    setState(() => _pairing = false);
    if (result.ok) {
      await _refresh();
    } else {
      _fail(
        errorLines(result.error ?? 'Could not connect', where: '$host:$port'),
      );
    }
  }

  int? get _portValue {
    final int? port = int.tryParse(_port.text.trim());
    return port != null && port >= 1 && port <= 65535 ? port : null;
  }

  bool get _canConnect =>
      !_pairing &&
      normalizePairingCode(_code.text) != null &&
      _host.text.trim().isNotEmpty &&
      _portValue != null;

  void _connect() {
    final String? code = normalizePairingCode(_code.text);
    final int? port = _portValue;
    if (!_canConnect || code == null || port == null) return;
    _pair(_host.text.trim(), port, code);
  }

  void _edited() => setState(() => _localError = null);

  /// Shows [lines] in the error card and scrolls it into view (no animation).
  void _fail(List<String> lines) {
    setState(() => _localError = lines);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final BuildContext? context = _errorKey.currentContext;
      if (mounted && context != null) Scrollable.ensureVisible(context);
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _localError = null);
    try {
      await action();
    } catch (e) {
      if (mounted) _fail(<String>[_messageOf(e)]);
    }
  }

  Future<void> _open(RecentProject project) {
    if (!project.compatible) {
      // It needs another shell: say what to do instead of opening it.
      _fail(<String>[
        project.reason ??
            'This project needs a different Perch shell. Run '
                '`flutter run -d perch` once from that project.',
      ]);
      return Future<void>.value();
    }
    return _run(() async {
      await _client.openProject(project.id);
    });
  }

  Future<void> _forget(RecentProject project) async {
    setState(() => _menu = null);
    await _run(() async {
      await _client.forget(project.id);
      await _refresh();
    });
  }

  Future<void> _disconnect() => _run(() async {
        await _client.disconnect();
        await _refresh();
      });

  Future<void> _clearCache() => _run(() async {
        await _client.clearCache();
        await _refresh();
      });

  void _openSettings() {
    Navigator.of(context).push(
      perchRoute<void>(
        (BuildContext context) => SettingsScreen(
          state: _state,
          onClearCache: _clearCache,
        ),
      ),
    );
  }

  List<String>? get _errorLines {
    final List<String>? local = _localError;
    if (local != null) return local;
    final String? error = _stateError;
    if (error == null) return null;
    final String host = _host.text.trim();
    return errorLines(
      error,
      where: host.isEmpty ? 'the server' : '$host:${_port.text.trim()}',
    );
  }

  @override
  Widget build(BuildContext context) {
    final LauncherState state = _state.value;
    final bool paired = state.paired;
    final DateTime now = (widget.now ?? DateTime.now)();
    final List<String>? error = _errorLines;
    final double keyboard = MediaQuery.of(context).viewInsets.bottom;
    return PerchScreen(
      child: Stack(
        children: <Widget>[
          SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(20, 20, 20, 32 + keyboard),
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    const SizedBox(height: 24),
                    Center(
                      child: IdleHeader(
                        platformLabel: widget.platformLabel,
                        connectedName: paired
                            ? (state.server?.name ?? 'your laptop')
                            : null,
                        connectedAddress: paired ? state.server?.address : null,
                      ),
                    ),
                    if (paired) ...<Widget>[
                      const SizedBox(height: 18),
                      Center(
                        child: SizedBox(
                          width: 180,
                          child: PerchButton(
                            key: const Key('launcher-disconnect'),
                            label: 'Disconnect',
                            icon: LucideData.unplug,
                            kind: PerchButtonKind.outline,
                            height: 44,
                            onPressed: _disconnect,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 28),
                    if (!paired) ...<Widget>[
                      _connectCard(error),
                      const SizedBox(height: 16),
                    ] else if (error != null) ...<Widget>[
                      _ErrorCard(key: _errorKey, lines: error),
                      const SizedBox(height: 16),
                    ],
                    const SizedBox(height: 8),
                    const Padding(
                      padding: EdgeInsets.only(left: 4),
                      child: SectionLabel('Recent projects'),
                    ),
                    const SizedBox(height: 10),
                    _recents(state.recents, now),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            top: 6,
            right: 8,
            child: IconCircleButton(
              key: const Key('settings-button'),
              label: 'Settings',
              icon: LucideData.settings,
              filled: true,
              onTap: _openSettings,
            ),
          ),
          if (_menu != null)
            Positioned.fill(
              child: PerchSheet(
                key: const Key('recent-menu'),
                title: _menu!.name,
                message: '${_menu!.server} · '
                    '${formatLastUsed(now, _menu!.lastUsed)}',
                onDismiss: () => setState(() => _menu = null),
                actions: <Widget>[
                  PerchButton(
                    key: const Key('recent-forget'),
                    label: 'Forget project',
                    icon: LucideData.trash,
                    kind: PerchButtonKind.danger,
                    onPressed: () => _forget(_menu!),
                  ),
                  PerchButton(
                    key: const Key('recent-menu-cancel'),
                    label: 'Cancel',
                    icon: LucideData.x,
                    kind: PerchButtonKind.outline,
                    onPressed: () => setState(() => _menu = null),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// The pairing form; an error shows right under its button, where the user
  /// is looking.
  Widget _connectCard(List<String>? error) {
    return PerchCard(
      key: const Key('launcher-connect'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const IconBadge(LucideData.qrCode),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    const Text(
                      'Connect to your laptop',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        height: 1.25,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'Run perch serve, then scan its QR code with your '
                      'camera or enter the code it shows.',
                      style: kMutedStyle.copyWith(fontSize: 13.5),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 22),
          LabeledField(
            key: const Key('launcher-code'),
            label: 'Code',
            hint: 'ABC-234',
            controller: _code,
            focusNode: _codeFocus,
            textAlign: TextAlign.center,
            fontSize: 26,
            letterSpacing: 4,
            textCapitalization: TextCapitalization.characters,
            textInputAction: TextInputAction.next,
            inputFormatters: const <TextInputFormatter>[_CodeFormatter()],
            onChanged: (_) => _edited(),
          ),
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: LabeledField(
                  key: const Key('launcher-host'),
                  label: 'Host',
                  hint: '192.168.1.50',
                  leading: LucideData.laptop,
                  controller: _host,
                  focusNode: _hostFocus,
                  keyboardType: TextInputType.url,
                  textInputAction: TextInputAction.next,
                  onChanged: (_) {
                    _hostTouched = true;
                    _edited();
                  },
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 104,
                child: LabeledField(
                  key: const Key('launcher-port'),
                  label: 'Port',
                  controller: _port,
                  focusNode: _portFocus,
                  keyboardType: TextInputType.number,
                  textInputAction: TextInputAction.done,
                  inputFormatters: <TextInputFormatter>[
                    LengthLimitingTextInputFormatter(5),
                  ],
                  onChanged: (_) {
                    _portTouched = true;
                    _edited();
                  },
                  onSubmitted: (_) => _connect(),
                ),
              ),
            ],
          ),
          const SizedBox(height: 22),
          PerchButton(
            key: const Key('launcher-connect-button'),
            label: 'Connect',
            icon: LucideData.wifi,
            onPressed: _canConnect ? _connect : null,
          ),
          if (_pairing) ...<Widget>[
            const SizedBox(height: 12),
            const Text(
              'Connecting…',
              key: Key('launcher-connecting'),
              textAlign: TextAlign.center,
              style: kMutedStyle,
            ),
          ],
          if (error != null) ...<Widget>[
            const SizedBox(height: 14),
            _ErrorCard(key: _errorKey, lines: error),
          ],
        ],
      ),
    );
  }

  Widget _recents(List<RecentProject> recents, DateTime now) {
    if (recents.isEmpty) {
      return const PerchCard(
        padding: EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        child: Column(
          children: <Widget>[
            IconBadge(
              LucideData.folder,
              color: PerchColors.muted,
              size: 48,
            ),
            SizedBox(height: 14),
            Text(
              'No projects yet',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            SizedBox(height: 4),
            Text(
              'Open a project from your laptop and it shows up here.',
              textAlign: TextAlign.center,
              style: kMutedStyle,
            ),
          ],
        ),
      );
    }
    return PerchCard(
      padding: EdgeInsets.zero,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(21),
        child: Column(
          children: <Widget>[
            for (int i = 0; i < recents.length; i++) ...<Widget>[
              if (i > 0)
                const Padding(
                  padding: EdgeInsets.only(left: 76),
                  child: DecoratedBox(
                    decoration: BoxDecoration(color: PerchColors.hairline),
                    child: SizedBox(height: 1, width: double.infinity),
                  ),
                ),
              _RecentRow(
                key: Key('recent-${recents[i].id}'),
                project: recents[i],
                when: formatLastUsed(now, recents[i].lastUsed),
                onTap: () => _open(recents[i]),
                onLongPress: () => setState(() => _menu = recents[i]),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ErrorCard extends StatelessWidget {
  const _ErrorCard({required this.lines, super.key});

  final List<String> lines;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: PerchCard(
        key: const Key('launcher-error'),
        color: PerchColors.dangerSurface,
        borderColor: PerchColors.dangerBorder,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Padding(
              padding: EdgeInsets.only(top: 1),
              child: LucideIcon(
                LucideData.circleX,
                size: 20,
                color: PerchColors.danger,
                strokeWidth: 1.9,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  for (int i = 0; i < lines.length; i++) ...<Widget>[
                    if (i > 0) const SizedBox(height: 3),
                    Text(
                      lines[i],
                      style: i == 0
                          ? const TextStyle(
                              color: PerchColors.danger,
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            )
                          : const TextStyle(
                              color: PerchColors.danger,
                              fontSize: 13.5,
                              height: 1.35,
                            ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RecentRow extends StatelessWidget {
  const _RecentRow({
    required this.project,
    required this.when,
    required this.onTap,
    required this.onLongPress,
    super.key,
  });

  final RecentProject project;
  final String when;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final String initial =
        project.name.isEmpty ? '?' : project.name.substring(0, 1).toUpperCase();
    final String detail =
        project.server.isEmpty ? when : '${project.server} · $when';
    const String badge = 'Needs a different shell';
    return Semantics(
      button: true,
      label: project.compatible
          ? '${project.name}, $detail'
          : '${project.name}, $detail, $badge',
      onLongPress: onLongPress,
      excludeSemantics: true,
      child: Pressable(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
          child: Row(
            children: <Widget>[
              DecoratedBox(
                decoration: const BoxDecoration(
                  color: PerchColors.inkRaised,
                  shape: BoxShape.circle,
                ),
                child: SizedBox(
                  width: 40,
                  height: 40,
                  child: Center(
                    child: Text(
                      initial,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      project.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      detail,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: kMutedStyle.copyWith(fontSize: 13),
                    ),
                    if (!project.compatible) ...<Widget>[
                      const SizedBox(height: 6),
                      _IncompatibleBadge(
                        key: Key('recent-incompatible-${project.id}'),
                        text: badge,
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              const LucideIcon(
                LucideData.chevronRight,
                size: 18,
                color: PerchColors.faint,
                strokeWidth: 1.9,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A small warning pill: this project needs another shell.
class _IncompatibleBadge extends StatelessWidget {
  const _IncompatibleBadge({required this.text, super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: PerchColors.dangerSurface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: PerchColors.dangerBorder),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const LucideIcon(
                LucideData.puzzle,
                size: 13,
                color: PerchColors.danger,
                strokeWidth: 1.9,
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: PerchColors.danger,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
