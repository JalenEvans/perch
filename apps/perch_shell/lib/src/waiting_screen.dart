import 'dart:async';

import 'package:flutter/widgets.dart';

import 'perch_bird.dart';

/// Placeholder screen shown while Perch waits for a connection.
///
/// Idle animation (a "listening" pattern): the ink bird sits on a solid
/// off-white disc that breathes gently, while three translucent ripples are
/// emitted from behind the disc, and three dots cycle next to the status text
/// (500 ms per step). With reduced motion (`MediaQuery.disableAnimations`)
/// there are no ripples, the disc is static, the dots are a fixed ellipsis and
/// nothing schedules a frame.
class WaitingScreen extends StatefulWidget {
  const WaitingScreen({required this.platformLabel, super.key});

  /// Human-readable platform name, injected so it is testable.
  final String platformLabel;

  @override
  State<WaitingScreen> createState() => _WaitingScreenState();
}

/// Maps a repeating 0..1 value to a wave's own 0..1 phase, delayed by [shift].
class _Phase extends Animatable<double> {
  const _Phase(this.shift);

  final double shift;

  @override
  double transform(double t) => (t - shift) % 1.0;
}

class _WaitingScreenState extends State<WaitingScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  static const Color _background = Color(0xFF121212);
  static const Color _foreground = Color(0xFFEEEEEE);
  static const Color _disc = Color(0xFFF2F4F8);
  static const Color _ink = Color(0xFF1B1F2A);
  static const double _discSize = 200;
  static const TextStyle _statusStyle = TextStyle(fontSize: 24);
  static const String _reducedDots = '…';

  static const int _waves = 3;
  static const Duration _waveLife = Duration(milliseconds: 2400);
  // 0.8 s between waves, as a fraction of a wave's life.
  static const double _waveGap = 1 / _waves;

  static final Animatable<double> _waveScale = Tween<double>(
    begin: 1,
    end: 2.2,
  ).chain(CurveTween(curve: Curves.easeOut));
  static final Animatable<double> _waveFade =
      Tween<double>(begin: 0.15, end: 0);
  static final Animatable<double> _discBreath = Tween<double>(
    begin: 1,
    end: 1.04,
  ).chain(CurveTween(curve: Curves.easeInOut));

  AnimationController? _ripples;
  AnimationController? _breath;
  Timer? _dotsTimer;
  int _dotStep = 0;
  bool? _reduced;
  // True while the app is paused or detached: nothing may run then.
  bool _inBackground = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final AppLifecycleState? state = WidgetsBinding.instance.lifecycleState;
    _inBackground = state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool reduced =
        MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (reduced == _reduced) return;
    _reduced = reduced;
    _disposeAnimations();
    if (!reduced) {
      _dotStep = 0;
      _ripples = AnimationController(vsync: this, duration: _waveLife);
      _breath = AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 1200),
      );
      // The ripples stay in the tree even in the background, just frozen.
      if (!_inBackground) _run();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        _inBackground = true;
        _freeze();
      case AppLifecycleState.resumed:
        _inBackground = false;
        if (!(_reduced ?? true)) _run();
      default:
        break; // inactive (and any newer state) is only a transition
    }
  }

  /// Starts (or restarts) the animations and the dots timer; never two timers.
  void _run() {
    _ripples?.repeat();
    _breath?.repeat(reverse: true);
    _dotsTimer?.cancel();
    _dotsTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (mounted) setState(() => _dotStep = (_dotStep + 1) % 3);
    });
  }

  /// Stops the timer and the tickers, keeping the widgets where they are.
  void _freeze() {
    _dotsTimer?.cancel();
    _dotsTimer = null;
    _ripples?.stop();
    _breath?.stop();
  }

  void _disposeAnimations() {
    _dotsTimer?.cancel();
    _dotsTimer = null;
    _ripples?.dispose();
    _ripples = null;
    _breath?.dispose();
    _breath = null;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _disposeAnimations();
    super.dispose();
  }

  Widget _ripple(AnimationController controller, int i) {
    final _Phase phase = _Phase(i * _waveGap);
    return FadeTransition(
      key: Key('perch-ripple-$i'),
      opacity: controller.drive(_waveFade.chain(phase)),
      child: ScaleTransition(
        scale: controller.drive(_waveScale.chain(phase)),
        child: const SizedBox(
          width: _discSize,
          height: _discSize,
          child: DecoratedBox(
            decoration: BoxDecoration(shape: BoxShape.circle, color: _disc),
          ),
        ),
      ),
    );
  }

  Widget _hero() {
    final AnimationController? ripples = _ripples;
    final AnimationController? breath = _breath;
    // The bird is cached in its own layer, so the breath only re-transforms it.
    Widget disc = const SizedBox(
      width: _discSize,
      height: _discSize,
      child: DecoratedBox(
        key: Key('perch-disc'),
        decoration: BoxDecoration(shape: BoxShape.circle, color: _disc),
        child: Center(
          child: RepaintBoundary(
            child: PerchBird(width: _discSize, ink: _ink),
          ),
        ),
      ),
    );
    if (breath != null) {
      disc = ScaleTransition(
        key: const Key('perch-disc-breath'),
        scale: breath.drive(_discBreath),
        child: disc,
      );
    }
    // The ripples overflow the 200 box (no clipping), so they never move the
    // layout; they are painted first, i.e. behind the disc. The whole hero is
    // one repaint boundary, so the animation never repaints the texts.
    return RepaintBoundary(
      child: SizedBox(
        width: _discSize,
        height: _discSize,
        child: Stack(
          alignment: Alignment.center,
          clipBehavior: Clip.none,
          children: <Widget>[
            if (ripples != null)
              for (int i = 0; i < _waves; i++) _ripple(ripples, i),
            disc,
          ],
        ),
      ),
    );
  }

  Widget _status() {
    // An invisible "..." reserves the dots' width, so the layout never shifts.
    const Widget slotSizer = Opacity(
      opacity: 0,
      child: Text('...', style: _statusStyle),
    );
    final String dots = _reduced ?? false ? _reducedDots : '.' * (_dotStep + 1);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        slotSizer, // balances the dots slot so the status stays centred
        const Flexible(
          child: Text('Waiting for connection', style: _statusStyle),
        ),
        Stack(
          alignment: Alignment.centerLeft,
          children: <Widget>[
            slotSizer,
            Text(
              dots,
              key: const Key('perch-dots'),
              style: _statusStyle,
              softWrap: false,
              textAlign: TextAlign.left,
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: _background,
      child: SafeArea(
        child: Center(
          child: Semantics(
            container: true,
            label: 'Perch on ${widget.platformLabel}: waiting for connection',
            child: ExcludeSemantics(
              child: DefaultTextStyle(
                style: const TextStyle(color: _foreground, fontSize: 18),
                textAlign: TextAlign.center,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    _hero(),
                    const SizedBox(height: 28),
                    const Text(
                      'Perch',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 2,
                      ),
                    ),
                    const SizedBox(height: 16),
                    _status(),
                    const SizedBox(height: 8),
                    Text(widget.platformLabel),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
