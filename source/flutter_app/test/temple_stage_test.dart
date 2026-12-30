import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:khmer_translator/ui/temple_stage.dart';

void main() {
  group('templeBarHeight', () {
    test('is symmetric about the centre', () {
      for (final width in [360.0, 800.0, 899.0, 900.0, 1333.0]) {
        for (var d = 0.0; d < width / 2; d += 7) {
          final left = templeBarHeight(width / 2 - d, width, 300);
          final right = templeBarHeight(width / 2 + d, width, 300);
          expect(left, closeTo(right, 1e-9), reason: 'width $width, d $d');
        }
      }
    });

    test('the centre is the tallest point', () {
      for (final width in [360.0, 800.0, 1333.0]) {
        final centre = templeBarHeight(width / 2, width, 300);
        for (var d = 1.0; d < width / 2; d += 3) {
          expect(templeBarHeight(width / 2 + d, width, 300), lessThanOrEqualTo(centre),
              reason: 'width $width, d $d');
        }
      }
    });

    test('the five tower tops stand higher than the points between them', () {
      // Wide stage: tower offsets and heights from the spec.
      const width = 1333.0;
      const towers = [0.0, -168.0, 168.0, -336.0, 336.0];
      final tops = [for (final o in towers) templeBarHeight(width / 2 + o, width, 300)];
      // Midway between neighbouring towers (and beyond the outermost ones).
      final middles = [-420.0, -252.0, -84.0, 84.0, 252.0, 420.0];
      for (final m in middles) {
        final h = templeBarHeight(width / 2 + m, width, 300);
        for (final top in tops) {
          expect(top, greaterThan(h), reason: 'midway $m');
        }
      }
      // The central tower is the tallest of all.
      expect(tops[0], tops.reduce((a, b) => a > b ? a : b));

      // Narrow stage: offsets scale by k = width / 800.
      const narrow = 360.0;
      const k = narrow / 800;
      const narrowTowers = [0.0, -126.0, 126.0, -252.0, 252.0];
      final narrowTops = [for (final o in narrowTowers) templeBarHeight(narrow / 2 + o * k, narrow, 300)];
      // Points between towers: the central and second towers overlap, so use
      // the gap between the second and outer towers (-87), points beyond the
      // outer towers, and the step edges.
      final narrowMiddles = [-300.0, -200.0, -87.0, 87.0, 200.0, 300.0];
      for (final m in narrowMiddles) {
        final h = templeBarHeight(narrow / 2 + m, narrow, 300);
        for (final top in narrowTops) {
          expect(top, greaterThan(h), reason: 'midway $m');
        }
      }
    });

    test('at width 360 the steps stand at 45/300 and 66/300 outside the towers', () {
      const width = 360.0;
      // k = 0.45: the inner step ends at 85.5, the second tower ends at
      // 56.7 + 27.9 = 84.6, the outer tower starts at 113.4 - 24.3 = 89.1,
      // the outer step ends at 139.5 and the outer tower ends at 137.7.
      // So d = 85 shows the inner step and d = 87 the outer step, both clear
      // of every tower.
      expect(templeBarHeight(width / 2 + 85, width, 300), closeTo(66, 1e-9));
      expect(templeBarHeight(width / 2 + 87, width, 300), closeTo(45, 1e-9));
    });
  });

  group('TempleStage', () {
    Future<void> pumpStage(
      WidgetTester tester, {
      required double width,
      bool active = false,
      ValueNotifier<double>? level,
      VoidCallback? onTap,
    }) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: TempleStage(
            level: level ?? ValueNotifier<double>(0),
            active: active,
            height: 240,
            child: GestureDetector(onTap: onTap, child: const Text('mic')),
          ),
        ),
      ));
      await tester.pump();
    }

    testWidgets('paints at narrow width 360 without exceptions', (tester) async {
      await pumpStage(tester, width: 360, active: true, level: ValueNotifier<double>(0.8));
      expect(find.byType(TempleStage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('paints at wide width 1333 without exceptions', (tester) async {
      await pumpStage(tester, width: 1333, active: true, level: ValueNotifier<double>(0.5));
      expect(find.byType(TempleStage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the ripple stops when the stage goes inactive', (tester) async {
      await pumpStage(tester, width: 1000, active: true, level: ValueNotifier<double>(0.6));
      // While active the controller repeats forever; pumpAndSettle would time
      // out, so advance a few frames instead.
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));

      // Turn it off: the controller stops and the widget tree settles.
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: TempleStage(
            level: ValueNotifier<double>(0.6),
            active: false,
            height: 240,
            child: const Text('mic'),
          ),
        ),
      ));
      await tester.pumpAndSettle(); // finishes: nothing keeps running.
      expect(tester.takeException(), isNull);
    });

    testWidgets('the child is tappable', (tester) async {
      var taps = 0;
      await pumpStage(tester, width: 1000, onTap: () => taps++);
      await tester.tap(find.text('mic'));
      expect(taps, 1);
    });

    testWidgets('the bars really repaint while the ripple runs', (tester) async {
      await pumpStage(tester, width: 1000, active: true, level: ValueNotifier<double>(1.0));

      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.descendant(of: find.byType(TempleStage), matching: find.byType(RepaintBoundary)),
      );

      Future<Uint8List> capture() async {
        final bytes = await tester.runAsync<Uint8List>(() async {
          final image = await boundary.toImage(pixelRatio: 1);
          final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
          image.dispose();
          return data!.buffer.asUint8List();
        });
        return bytes!;
      }

      // Advance the ripple and capture the painted stage twice; the bars must
      // differ between the two frames.
      await tester.pump(const Duration(milliseconds: 100));
      final first = await capture();
      await tester.pump(const Duration(milliseconds: 100));
      final second = await capture();

      expect(second, isNot(equals(first)));
    });
  });
}