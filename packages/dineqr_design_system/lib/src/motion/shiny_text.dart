import 'package:flutter/material.dart';

/// Text with a band of light sweeping across it, repeating forever (the
/// same "shiny text" as the web apps' `.text-shiny`). The text keeps the
/// colour of [style]; [shine] is the colour of the passing band.
///
/// The sweep repeats even when the device asks for reduced motion: it is
/// light passing over still text, nothing moves.
class ShinyText extends StatefulWidget {
  const ShinyText(
    this.text, {
    super.key,
    this.style,
    this.shine = const Color(0xFFFFC46B),
    this.period = const Duration(milliseconds: 3200),
    this.maxLines,
    this.overflow,
    this.textAlign,
  });

  final String text;
  final TextStyle? style;
  final Color shine;

  /// One sweep plus the rest before the next.
  final Duration period;
  final int? maxLines;
  final TextOverflow? overflow;
  final TextAlign? textAlign;

  @override
  State<ShinyText> createState() => _ShinyTextState();
}

class _ShinyTextState extends State<ShinyText>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.period,
  )..repeat();

  @override
  void didUpdateWidget(ShinyText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.period != widget.period) {
      _controller
        ..duration = widget.period
        ..repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style.merge(widget.style);
    final base = style.color ?? Colors.white;
    final text = Text(
      widget.text,
      style: style.copyWith(color: Colors.white),
      maxLines: widget.maxLines,
      overflow: widget.overflow,
      textAlign: widget.textAlign,
    );
    return Semantics(
      label: widget.text,
      excludeSemantics: true,
      child: AnimatedBuilder(
        animation: _controller,
        child: text,
        builder: (context, child) {
          // The band crosses during the first 70% of the period, then rests.
          final t = Curves.easeInOutCubic.transform(
            (_controller.value / 0.7).clamp(0.0, 1.0),
          );
          return ShaderMask(
            blendMode: BlendMode.srcIn,
            shaderCallback: (bounds) => LinearGradient(
              begin: const Alignment(-1, -0.35),
              end: const Alignment(1, 0.35),
              colors: [base, base, widget.shine, base, base],
              stops: const [0, 0.38, 0.5, 0.62, 1],
              transform: _Slide(-1.6 + 3.2 * t),
            ).createShader(bounds),
            child: child,
          );
        },
      ),
    );
  }
}

/// Moves the gradient sideways by [fraction] of the text width.
class _Slide extends GradientTransform {
  const _Slide(this.fraction);

  final double fraction;

  @override
  Matrix4? transform(Rect bounds, {TextDirection? textDirection}) =>
      Matrix4.translationValues(bounds.width * fraction, 0, 0);
}
