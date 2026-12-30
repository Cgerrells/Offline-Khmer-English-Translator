import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// Height of the sound bar at [x] on a stage [width] wide whose tallest tower
/// is [height] tall: the silhouette of Angkor Wat, five towers on two steps.
///
/// Pure function; symmetric about the centre of the stage.
double templeBarHeight(double x, double width, double height) {
  final d = x - width / 2;
  final ad = d.abs();
  final s = height / 300;

  // Towers as (offset, towerHeight, halfWidth), and the step heights.
  final List<(double, double, double)> towers;
  final double stepOuter;
  final double stepInner;
  final double towerBase;
  final double stepOuterHeight;
  final double stepInnerHeight;
  if (width >= 900) {
    towers = const [
      (0, 300, 92),
      (-168, 216, 74),
      (168, 216, 74),
      (-336, 150, 62),
      (336, 150, 62),
    ];
    stepOuter = 420;
    stepInner = 250;
    towerBase = 56;
    stepOuterHeight = 56;
    stepInnerHeight = 80;
  } else {
    final k = width / 800;
    towers = [
      (0, 300, 84 * k),
      (-126 * k, 207, 62 * k),
      (126 * k, 207, 62 * k),
      (-252 * k, 138, 54 * k),
      (252 * k, 138, 54 * k),
    ];
    stepOuter = 310 * k;
    stepInner = 190 * k;
    towerBase = 45;
    stepOuterHeight = 45;
    stepInnerHeight = 66;
  }

  // A gentle ripple under the temple; abs(d) keeps it symmetric.
  var h = 10 + 7 * (math.sin(ad * 0.05) + math.cos(ad * 0.021)).abs();

  // The two stone steps replace the ripple.
  if (ad < stepOuter) h = stepOuterHeight;
  if (ad < stepInner) h = stepInnerHeight;

  // Each tower rises from the steps in a rounded, tapering curve.
  for (final (offset, towerHeight, halfWidth) in towers) {
    final t = (d - offset).abs() / halfWidth;
    if (t < 1) {
      final q = 1 - math.pow(t, 1.15);
      h = math.max(h, towerBase + (towerHeight - towerBase) * (((q * 7).round() / 7) * 0.55 + q * 0.45));
    }
  }
  return h * s;
}

/// Gold bars whose heights trace the five towers of Angkor Wat, standing on a
/// base line with a faint reflection below.
class TempleBarsPainter extends CustomPainter {
  TempleBarsPainter({
    required this.phase,
    required this.level,
    required this.active,
  }) : super(repaint: Listenable.merge([phase, level]));

  /// 0..1 loop of the ripple; drives the repaint while listening.
  final Animation<double> phase;

  /// Microphone level, 0..1.
  final ValueListenable<double> level;

  /// True while the voice is being heard: the temple ripples and glows.
  final bool active;

  static const double _barWidth = 8;
  static const double _barStep = 14;
  static const double _baseGap = 40;
  static const double _reflectionGap = 8;

  @override
  void paint(Canvas canvas, Size size) {
    final width = size.width;
    final baseY = size.height - _baseGap;
    // The tallest tower (300 units) must fit above the base line.
    final templeHeight = math.min((size.height - _baseGap) / 1.35, 300.0);
    final p = phase.value;
    final l = level.value;

    final barPaint = Paint();
    final reflectionPaint = Paint()..color = AppColors.accent.withValues(alpha: 0.16);

    final count = ((width / 2 - _barWidth / 2) / _barStep).floor();
    for (var i = -count; i <= count; i++) {
      final d = i * _barStep;
      final x = width / 2 + d;
      var h = templeBarHeight(x, width, templeHeight);
      if (active) {
        // The temple ripples with the voice but keeps its shape.
        h *= 1 + l * 0.35 * math.sin(2 * math.pi * (p * 3 + d / 90));
      }
      h = h.clamp(0.0, baseY); // never above the stage

      var alpha = 0.35 + 0.65 * math.max(0.0, 1 - d.abs() / (width / 2));
      if (!active) alpha *= 0.55;
      barPaint.color = AppColors.accent.withValues(alpha: alpha);

      final bar = RRect.fromRectAndRadius(
        Rect.fromLTWH(x - _barWidth / 2, baseY - h, _barWidth, h),
        const Radius.circular(4),
      );
      canvas.drawRRect(bar, barPaint);

      final reflectionHeight = math.min(32.0, 0.3 * h);
      final reflection = RRect.fromRectAndRadius(
        Rect.fromLTWH(x - _barWidth / 2, baseY + _reflectionGap, _barWidth, reflectionHeight),
        const Radius.circular(4),
      );
      canvas.drawRRect(reflection, reflectionPaint);
    }
  }

  @override
  bool shouldRepaint(TempleBarsPainter oldDelegate) =>
      oldDelegate.phase != phase ||
      oldDelegate.level != level ||
      oldDelegate.active != active;
}

/// A full-width stage of gold sound bars shaped like Angkor Wat, with the
/// round microphone button standing in the middle.
class TempleStage extends StatefulWidget {
  const TempleStage({
    super.key,
    required this.level,
    required this.active,
    required this.height,
    required this.child,
  });

  /// Microphone level, 0..1.
  final ValueListenable<double> level;

  /// True while the voice is being heard.
  final bool active;

  /// Height of the stage.
  final double height;

  /// The microphone button, centred in front of the temple.
  final Widget child;

  @override
  State<TempleStage> createState() => _TempleStageState();
}

class _TempleStageState extends State<TempleStage> with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: const Duration(seconds: 3));
    widget.level.addListener(_syncController);
  }

  @override
  void didUpdateWidget(covariant TempleStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.level != widget.level) {
      oldWidget.level.removeListener(_syncController);
      widget.level.addListener(_syncController);
    }
    _syncController();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _animationsOff = MediaQuery.disableAnimationsOf(context);
    _syncController();
  }

  /// Quieter than this the ripple can't be seen, so it doesn't run (saves power).
  static const double _silence = 0.02;

  /// The ripple runs only while there is sound and animations are allowed.
  void _syncController() {
    final run = widget.active && widget.level.value > _silence && !_animationsOff;
    if (run == _controller.isAnimating) return;
    run ? _controller.repeat() : _controller.stop();
  }

  bool _animationsOff = false;

  @override
  void dispose() {
    widget.level.removeListener(_syncController);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      height: widget.height,
      child: Stack(
        children: [
          Positioned.fill(
            child: ExcludeSemantics(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: TempleBarsPainter(
                    phase: _controller,
                    level: widget.level,
                    active: widget.active,
                  ),
                ),
              ),
            ),
          ),
          // The mic button stands in the middle, its centre 56 px above the
          // base line (which sits 40 px above the bottom).
          Align(
            alignment: Alignment.center,
            child: Transform.translate(
              offset: Offset(0, widget.height / 2 - 96),
              child: widget.child,
            ),
          ),
        ],
      ),
    );
  }
}