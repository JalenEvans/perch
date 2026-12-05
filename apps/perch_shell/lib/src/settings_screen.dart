import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';

import 'brand.dart';
import 'launcher_client.dart';
import 'lucide.dart';
import 'ui.dart';

/// The Settings screen: the server, the build, a short about and the cache.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    required this.state,
    required this.onClearCache,
    super.key,
  });

  /// The live launcher state; the screen follows it while it is open.
  final ValueListenable<LauncherState> state;

  /// Clears the downloaded builds (the launcher then refreshes its state).
  final Future<void> Function() onClearCache;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _confirming = false;

  Future<void> _clear() async {
    setState(() => _confirming = false);
    await widget.onClearCache();
  }

  @override
  Widget build(BuildContext context) {
    return PerchScreen(
      key: const Key('settings-screen'),
      child: ValueListenableBuilder<LauncherState>(
        valueListenable: widget.state,
        builder: (BuildContext context, LauncherState state, Widget? _) {
          return Stack(
            children: <Widget>[
              Column(
                children: <Widget>[
                  _topBar(context),
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 440),
                          child: _content(state),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (_confirming)
                Positioned.fill(
                  child: PerchSheet(
                    title: 'Clear the cache?',
                    message: 'Downloaded app builds are removed. They download '
                        'again the next time you open a project.',
                    onDismiss: () => setState(() => _confirming = false),
                    actions: <Widget>[
                      PerchButton(
                        key: const Key('settings-clear-confirm'),
                        label: 'Clear',
                        icon: LucideData.trash,
                        kind: PerchButtonKind.danger,
                        onPressed: _clear,
                      ),
                      PerchButton(
                        key: const Key('settings-clear-cancel'),
                        label: 'Cancel',
                        icon: LucideData.x,
                        kind: PerchButtonKind.outline,
                        onPressed: () => setState(() => _confirming = false),
                      ),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _topBar(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 20, 8),
      child: Row(
        children: <Widget>[
          IconCircleButton(
            key: const Key('settings-back'),
            label: 'Back',
            icon: LucideData.arrowLeft,
            onTap: () => Navigator.of(context).maybePop(),
          ),
          const SizedBox(width: 4),
          const Expanded(
            child: Text(
              'Settings',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }

  Widget _content(LauncherState state) {
    final LauncherServer? server = state.server;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const SizedBox(height: 8),
        const SectionLabel('Connection', icon: LucideData.laptop),
        const SizedBox(height: 8),
        PerchCard(
          key: const Key('settings-server'),
          child: server == null
              ? const _Value(
                  'Not connected',
                  detail: 'Pair with perch serve on your laptop.',
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    _Value(server.name, detail: server.address),
                    const SizedBox(height: 10),
                    Text(
                      state.paired ? 'Connected' : 'Last used, not connected',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: state.paired
                            ? PerchColors.offWhite
                            : PerchColors.faint,
                      ),
                    ),
                  ],
                ),
        ),
        const SizedBox(height: 24),
        const SectionLabel('This build', icon: LucideData.smartphone),
        const SizedBox(height: 8),
        PerchCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _LabeledValue(
                key: const Key('settings-shell-version'),
                label: 'Shell version',
                value: state.shellVersion.isEmpty ? '-' : state.shellVersion,
              ),
              const SizedBox(height: 14),
              const DecoratedBox(
                decoration: BoxDecoration(color: PerchColors.hairline),
                child: SizedBox(height: 1),
              ),
              const SizedBox(height: 14),
              _LabeledValue(
                key: const Key('settings-engine-rev'),
                label: 'Engine revision',
                value: state.engineRev.isEmpty ? '-' : state.engineRev,
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        const SectionLabel('Storage', icon: LucideData.folder),
        const SizedBox(height: 8),
        PerchCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const Text(
                'Downloaded app builds stay on this phone so that projects '
                'open faster.',
                style: kMutedStyle,
              ),
              const SizedBox(height: 16),
              PerchButton(
                key: const Key('settings-clear-cache'),
                label: 'Clear cache',
                icon: LucideData.trash,
                kind: PerchButtonKind.outline,
                onPressed: () => setState(() => _confirming = true),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        const SectionLabel('About', icon: LucideData.info),
        const SizedBox(height: 8),
        const PerchCard(
          key: Key('settings-about'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                'Perch',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
              ),
              SizedBox(height: 6),
              Text(
                'Develop Flutter apps on your laptop and run them on this '
                'phone: Perch streams the build and hot reload over your '
                'Wi-Fi.',
                style: kMutedStyle,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// A value with an optional muted detail line.
class _Value extends StatelessWidget {
  const _Value(this.value, {this.detail});

  final String value;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          value,
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
        ),
        if (detail != null) ...<Widget>[
          const SizedBox(height: 2),
          Text(detail!, style: kMutedStyle),
        ],
      ],
    );
  }
}

class _LabeledValue extends StatelessWidget {
  const _LabeledValue({required this.label, required this.value, super.key});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          label,
          style: const TextStyle(
            color: PerchColors.muted,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          value,
          style: const TextStyle(fontSize: 15, fontFamily: 'monospace'),
        ),
      ],
    );
  }
}
