import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

/// Gently falling snow for the December dashboard card.
///
/// Three depths of flakes (small and slow far away, larger and drifting more
/// up close), each swaying on its own, with a light wind. The snow is thick at
/// the top and fades out from about 40 % of the height to nearly nothing by
/// 70 %, so it never gets in the way of the figures below.
///
/// Flakes are generated, not looped, so the pattern never repeats. Honors the
/// system "reduce motion" setting (the flakes then stay still).
class ChristmasSnow extends StatefulWidget {
  /// Number of flakes for a 1000 px wide card; scales with the width.
  final int density;

  const ChristmasSnow({super.key, this.density = 200});

  @override
  State<ChristmasSnow> createState() => _ChristmasSnowState();
}

class _Flake {
  final double x; // 0–1 across
  final double y; // 0–1 start height
  final double speed; // card heights per second
  final double radius; // px
  final double swayAmp; // px
  final double swayFreq; // radians per second
  final double phase;
  final double opacity;
  final bool soft;

  const _Flake(this.x, this.y, this.speed, this.radius, this.swayAmp,
      this.swayFreq, this.phase, this.opacity, this.soft);
}

class _ChristmasSnowState extends State<ChristmasSnow>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final ValueNotifier<double> _time = ValueNotifier(0);
  final List<_Flake> _flakes = [];

  @override
  void initState() {
    super.initState();
    final r = math.Random(7);
    for (var i = 0; i < widget.density; i++) {
      // 0 = far, 1 = middle, 2 = near
      final layer = i % 10 < 5 ? 0 : (i % 10 < 8 ? 1 : 2);
      final radius = switch (layer) {
        0 => 1.3 + r.nextDouble() * 0.9,
        1 => 2.2 + r.nextDouble() * 1.2,
        _ => 3.4 + r.nextDouble() * 1.8,
      };
      _flakes.add(_Flake(
        r.nextDouble(),
        r.nextDouble(),
        switch (layer) {
          0 => 0.035 + r.nextDouble() * 0.02,
          1 => 0.055 + r.nextDouble() * 0.03,
          _ => 0.08 + r.nextDouble() * 0.04,
        },
        radius,
        4 + r.nextDouble() * (layer == 2 ? 14 : 8),
        0.5 + r.nextDouble() * 0.9,
        r.nextDouble() * math.pi * 2,
        switch (layer) {
          0 => 0.45 + r.nextDouble() * 0.2,
          1 => 0.65 + r.nextDouble() * 0.2,
          _ => 0.85 + r.nextDouble() * 0.15,
        },
        layer == 2,
      ));
    }
    _ticker = createTicker((elapsed) {
      _time.value = elapsed.inMicroseconds / 1e6;
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (still && _ticker.isActive) _ticker.stop();
    if (!still && !_ticker.isActive) _ticker.start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _time.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: RepaintBoundary(
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (rect) => const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color(0xFFFFFFFF),
              Color(0xFFFFFFFF),
              Color(0x40FFFFFF),
              Color(0x00FFFFFF),
            ],
            stops: [0.0, 0.38, 0.7, 0.92],
          ).createShader(rect),
          child: CustomPaint(
            painter: _SnowPainter(_flakes, _time),
            size: Size.infinite,
          ),
        ),
      ),
    );
  }
}

class _SnowPainter extends CustomPainter {
  final List<_Flake> flakes;
  final ValueNotifier<double> time;

  _SnowPainter(this.flakes, this.time) : super(repaint: time);

  static const _wind = 9.0; // px per second, drifting right

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final t = time.value;
    final hazeRect = Rect.fromLTWH(0, 0, size.width, size.height * 0.3);
    canvas.drawRect(
      hazeRect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x66FFFFFF), Color(0x00FFFFFF)],
        ).createShader(hazeRect),
    );
    // More flakes on wider cards, same look per area.
    final count =
        (flakes.length * (size.width / 1000)).clamp(30, flakes.length).round();
    final paint = Paint()..isAntiAlias = true;
    final soft = Paint()
      ..isAntiAlias = true
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.2);
    final span = size.height * 1.1;
    final shadow = Paint()
      ..isAntiAlias = true
      ..color = const Color(0x33000000)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.0);

    for (var i = 0; i < count; i++) {
      final f = flakes[i];
      final y = ((f.y + t * f.speed) % 1.0) * span - size.height * 0.05;
      var x = f.x * size.width +
          math.sin(t * f.swayFreq + f.phase) * f.swayAmp +
          t * _wind * (0.4 + f.radius / 4);
      x %= size.width + 20;
      x -= 10;
      final c = Offset(x, y);
      // A faint shadow keeps flakes visible against a bright sky.
      if (f.radius > 2) canvas.drawCircle(c, f.radius + 0.6, shadow);
      final p = f.soft ? soft : paint;
      p.color = Color.fromRGBO(255, 255, 255, f.opacity);
      canvas.drawCircle(c, f.radius, p);
    }
  }

  @override
  bool shouldRepaint(_SnowPainter old) => false;
}
