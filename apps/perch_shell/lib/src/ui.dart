import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'brand.dart';

/// The small widget kit of the launcher: plain Flutter widgets in the Perch
/// palette (no Material, no packages).

const TextStyle kBodyStyle = TextStyle(
  fontFamily: kFontFamily,
  color: PerchColors.offWhite,
  fontSize: 15,
  height: 1.3,
  fontWeight: FontWeight.w400,
  decoration: TextDecoration.none,
);

const TextStyle kMutedStyle = TextStyle(
  color: PerchColors.muted,
  fontSize: 14,
  height: 1.35,
);

/// The screen frame: dark background, body text style, safe area.
class PerchScreen extends StatelessWidget {
  const PerchScreen({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: PerchColors.background,
      child: DefaultTextStyle(
        style: kBodyStyle,
        child: SafeArea(child: child),
      ),
    );
  }
}

/// A rounded ink card on the dark background.
class PerchCard extends StatelessWidget {
  const PerchCard({
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.color = PerchColors.ink,
    this.borderColor = PerchColors.hairline,
    super.key,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color color;
  final Color borderColor;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: borderColor),
      ),
      child: Padding(padding: padding, child: child),
    );
  }
}

/// Wraps [child] with a pressed highlight and tap handlers.
class Pressable extends StatefulWidget {
  const Pressable({
    required this.child,
    this.onTap,
    this.onLongPress,
    this.radius = 0,
    this.highlight = const Color(0x14F2F4F8),
    super.key,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double radius;
  final Color highlight;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _down = false;

  void _set(bool down) {
    if (_down != down && mounted) setState(() => _down = down);
  }

  @override
  Widget build(BuildContext context) {
    final bool active = widget.onTap != null || widget.onLongPress != null;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      onTapDown: active ? (_) => _set(true) : null,
      onTapUp: active ? (_) => _set(false) : null,
      onTapCancel: active ? () => _set(false) : null,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          color: _down ? widget.highlight : const Color(0x00000000),
          borderRadius: BorderRadius.circular(widget.radius),
        ),
        child: widget.child,
      ),
    );
  }
}

enum PerchButtonKind { primary, outline, danger }

/// A full-width pill button; disabled when [onPressed] is null.
class PerchButton extends StatelessWidget {
  const PerchButton({
    required this.label,
    required this.onPressed,
    this.kind = PerchButtonKind.primary,
    this.height = 52,
    super.key,
  });

  final String label;
  final VoidCallback? onPressed;
  final PerchButtonKind kind;
  final double height;

  @override
  Widget build(BuildContext context) {
    final bool enabled = onPressed != null;
    final Color fill;
    final Color text;
    final Color? border;
    switch (kind) {
      case PerchButtonKind.primary:
        fill = enabled ? PerchColors.offWhite : PerchColors.inkRaised;
        text = enabled ? PerchColors.ink : PerchColors.faint;
        border = null;
      case PerchButtonKind.outline:
        fill = const Color(0x00000000);
        text = enabled ? PerchColors.offWhite : PerchColors.faint;
        border = PerchColors.border;
      case PerchButtonKind.danger:
        fill = const Color(0x00000000);
        text = enabled ? PerchColors.danger : PerchColors.faint;
        border = PerchColors.dangerBorder;
    }
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      excludeSemantics: true,
      child: Pressable(
        onTap: onPressed,
        radius: height / 2,
        highlight: kind == PerchButtonKind.primary
            ? const Color(0x1A1B1F2A)
            : const Color(0x14F2F4F8),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(height / 2),
            border: border == null ? null : Border.all(color: border),
          ),
          child: SizedBox(
            height: height,
            child: Center(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: text,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.2,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A 44 x 44 round icon button.
class IconCircleButton extends StatelessWidget {
  const IconCircleButton({
    required this.label,
    required this.onTap,
    required this.icon,
    this.filled = false,
    super.key,
  });

  final String label;
  final VoidCallback onTap;
  final CustomPainter icon;

  /// Draws a solid disc behind the icon (for a button floating over content).
  final bool filled;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: Pressable(
        onTap: onTap,
        radius: 22,
        child: DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: filled ? PerchColors.inkRaised : null,
            border: filled ? Border.all(color: PerchColors.border) : null,
          ),
          child: SizedBox(
            width: 44,
            height: 44,
            child: Center(
              child: SizedBox(
                width: 24,
                height: 24,
                child: CustomPaint(painter: icon),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A small caption above a section.
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: const TextStyle(
        color: PerchColors.muted,
        fontSize: 13,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.6,
      ),
    );
  }
}

/// A labelled text box: the label above, an [EditableText] in a rounded box
/// with an optional hint while empty.
class LabeledField extends StatelessWidget {
  const LabeledField({
    required this.label,
    required this.controller,
    required this.focusNode,
    this.hint,
    this.onChanged,
    this.onSubmitted,
    this.keyboardType,
    this.textInputAction,
    this.inputFormatters,
    this.textCapitalization = TextCapitalization.none,
    this.textAlign = TextAlign.start,
    this.fontSize = 17,
    this.letterSpacing = 0,
    super.key,
  });

  final String label;
  final TextEditingController controller;
  final FocusNode focusNode;
  final String? hint;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final List<TextInputFormatter>? inputFormatters;
  final TextCapitalization textCapitalization;
  final TextAlign textAlign;
  final double fontSize;
  final double letterSpacing;

  @override
  Widget build(BuildContext context) {
    final TextStyle style = TextStyle(
      fontFamily: kFontFamily,
      color: PerchColors.offWhite,
      fontSize: fontSize,
      fontWeight: FontWeight.w600,
      letterSpacing: letterSpacing,
      decoration: TextDecoration.none,
    );
    return Semantics(
      label: label,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            label,
            style: const TextStyle(
              color: PerchColors.muted,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          AnimatedBuilder(
            animation: Listenable.merge(<Listenable>[focusNode, controller]),
            builder: (BuildContext context, Widget? child) {
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: focusNode.requestFocus,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: PerchColors.background,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: focusNode.hasFocus
                          ? PerchColors.offWhite
                          : PerchColors.border,
                      width: focusNode.hasFocus ? 1.5 : 1,
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 13,
                    ),
                    child: Stack(
                      alignment: textAlign == TextAlign.center
                          ? Alignment.center
                          : Alignment.centerLeft,
                      children: <Widget>[
                        if (controller.text.isEmpty && hint != null)
                          IgnorePointer(
                            child: Text(
                              hint!,
                              maxLines: 1,
                              style: style.copyWith(
                                color: PerchColors.faint,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        child!,
                      ],
                    ),
                  ),
                ),
              );
            },
            child: EditableText(
              controller: controller,
              focusNode: focusNode,
              style: style,
              cursorColor: PerchColors.offWhite,
              backgroundCursorColor: PerchColors.faint,
              selectionColor: const Color(0x55F2F4F8),
              keyboardType: keyboardType,
              textInputAction: textInputAction,
              inputFormatters: inputFormatters,
              textCapitalization: textCapitalization,
              textAlign: textAlign,
              autocorrect: false,
              enableSuggestions: false,
              maxLines: 1,
              onChanged: onChanged,
              onSubmitted: onSubmitted,
            ),
          ),
        ],
      ),
    );
  }
}

/// A modal sheet over the screen: a scrim and a card at the bottom.
class PerchSheet extends StatelessWidget {
  const PerchSheet({
    required this.title,
    required this.actions,
    required this.onDismiss,
    this.message,
    super.key,
  });

  final String title;
  final String? message;
  final List<Widget> actions;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      scopesRoute: true,
      explicitChildNodes: true,
      label: title,
      child: Stack(
        children: <Widget>[
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onDismiss,
              child: const ColoredBox(color: PerchColors.scrim),
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: GestureDetector(
                  onTap: () {},
                  child: PerchCard(
                    color: PerchColors.inkRaised,
                    borderColor: PerchColors.border,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (message != null) ...<Widget>[
                          const SizedBox(height: 8),
                          Text(message!, style: kMutedStyle),
                        ],
                        const SizedBox(height: 20),
                        for (int i = 0; i < actions.length; i++) ...<Widget>[
                          if (i > 0) const SizedBox(height: 10),
                          actions[i],
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A gear, for the settings button.
class GearIcon extends CustomPainter {
  const GearIcon();

  @override
  void paint(Canvas canvas, Size size) {
    final Offset c = size.center(Offset.zero);
    final double r = size.width / 2;
    final Paint stroke = Paint()
      ..color = PerchColors.offWhite
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;
    canvas.drawCircle(c, r * 0.5, stroke..strokeWidth = 2);
    canvas.drawCircle(c, r * 0.17, stroke..strokeWidth = 2);
    stroke.strokeWidth = 3.2;
    for (int i = 0; i < 8; i++) {
      final double a = i * math.pi / 4;
      canvas.drawLine(
        c + Offset(math.cos(a), math.sin(a)) * (r * 0.68),
        c + Offset(math.cos(a), math.sin(a)) * (r * 0.9),
        stroke,
      );
    }
  }

  @override
  bool shouldRepaint(GearIcon oldDelegate) => false;
}

/// A left chevron, for back buttons.
class BackIcon extends CustomPainter {
  const BackIcon();

  @override
  void paint(Canvas canvas, Size size) {
    final Paint stroke = Paint()
      ..color = PerchColors.offWhite
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;
    final Path path = Path()
      ..moveTo(size.width * 0.62, size.height * 0.2)
      ..lineTo(size.width * 0.3, size.height * 0.5)
      ..lineTo(size.width * 0.62, size.height * 0.8);
    canvas.drawPath(path, stroke);
  }

  @override
  bool shouldRepaint(BackIcon oldDelegate) => false;
}

/// A small right chevron, for list rows.
class ChevronIcon extends StatelessWidget {
  const ChevronIcon({super.key});

  @override
  Widget build(BuildContext context) {
    return const SizedBox(
      width: 10,
      height: 16,
      child: CustomPaint(painter: _ChevronPainter()),
    );
  }
}

class _ChevronPainter extends CustomPainter {
  const _ChevronPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final Paint stroke = Paint()
      ..color = PerchColors.faint
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;
    final Path path = Path()
      ..moveTo(size.width * 0.15, size.height * 0.1)
      ..lineTo(size.width * 0.85, size.height * 0.5)
      ..lineTo(size.width * 0.15, size.height * 0.9);
    canvas.drawPath(path, stroke);
  }

  @override
  bool shouldRepaint(_ChevronPainter oldDelegate) => false;
}
