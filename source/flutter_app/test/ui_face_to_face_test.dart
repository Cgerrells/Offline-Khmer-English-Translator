import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/ondevice/language_lock.dart';
import 'package:khmer_translator/ai/translation_types.dart';
import 'package:khmer_translator/app/heat_guard.dart';
import 'package:khmer_translator/app/translator_controller.dart';
import 'package:khmer_translator/audio/audio_chunk.dart';
import 'package:khmer_translator/main.dart';
import 'package:khmer_translator/storage/settings.dart';
import 'package:khmer_translator/ui/face_to_face_view.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

// Khmer words, written as escapes so no literal Khmer letters live in this file.
const khmerText = '\u1781\u17BB\u179F\u1798\u17B6\u1793'; // "wrong meaning" in Khmer
const khmerTalk = '\u1785\u17bb\u1785\u178a\u17be\u1798\u17d2\u1794\u17b8\u1793\u17b7\u1799\u17b6\u1799'; // tap to talk
const khmerListening = '\u1780\u17c6\u1796\u17bb\u1784\u179f\u17d2\u178a\u17b6\u1794\u17cb'; // listening

TranslatedSegment _seg(String khmer, String english) =>
    TranslatedSegment(speaker: 'NEW1', start: 0, end: 2, khmer: khmer, english: english);

AudioChunk _chunk() =>
    AudioChunk(samples: Int16List(16000 * 2), startedAt: DateTime(2026, 1, 1, 10, 30));

void main() {
  /// Pumps the app with [lines]; the last line is newest.
  Future<Harness> pumpHome(
    WidgetTester tester,
    List<TranslatedSegment> lines, {
    Size size = const Size(400, 800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final h = Harness(translation: lines);
    h.narrator.canSpeakKhmer = true;
    await h.controller.init();
    await tester.pumpWidget(KhmerTranslatorApp(controller: h.controller));
    await tester.pump();
    await h.controller.start();
    h.capture.chunkController.add(_chunk());
    await tester.pumpAndSettle();
    return h;
  }

  Future<void> openFaceToFace(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Face-to-face view'));
    await tester.pumpAndSettle();
  }

  group('turning the view on and off', () {
    testWidgets('the top bar button turns it on', (tester) async {
      final h = await pumpHome(tester, [_seg(khmerText, 'Hello there')]);
      expect(find.byType(FaceToFaceView), findsNothing);
      expect(h.controller.settings.faceToFace, isFalse);
      await openFaceToFace(tester);
      expect(h.controller.settings.faceToFace, isTrue);
      expect(find.byType(FaceToFaceView), findsOneWidget);
    });

    testWidgets('the X button turns it off', (tester) async {
      final h = await pumpHome(tester, [_seg(khmerText, 'Hello there')]);
      await openFaceToFace(tester);
      await tester.tap(find.byTooltip('Close face-to-face view'));
      await tester.pumpAndSettle();
      expect(h.controller.settings.faceToFace, isFalse);
      expect(find.byType(FaceToFaceView), findsNothing);
    });
  });

  group('the two halves', () {
    testWidgets('each half shows its own language', (tester) async {
      await pumpHome(tester, [_seg(khmerText, 'Hello there')]);
      await openFaceToFace(tester);
      expect(find.text('Hello there'), findsOneWidget);
      expect(find.text(khmerText), findsOneWidget);
      // The talk buttons carry their own words.
      expect(find.text('Tap to talk'), findsOneWidget);
      expect(find.text(khmerTalk), findsOneWidget);
    });

    testWidgets('tapping each talk button talks for its side', (tester) async {
      final h = await pumpHome(tester, [_seg(khmerText, 'Hello there')]);
      await openFaceToFace(tester);
      await tester.tap(find.byKey(const ValueKey('talk-english')));
      await tester.pumpAndSettle();
      expect(h.controller.talking, SpokenLanguage.english);
      expect(find.text('Listening'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('talk-khmer')));
      await tester.pumpAndSettle();
      expect(h.controller.talking, SpokenLanguage.khmer);
      expect(find.text(khmerListening), findsOneWidget);
      // Close the microphone so no quiet timer is pending at the end.
      await tester.tap(find.byKey(const ValueKey('talk-khmer')));
      await tester.pumpAndSettle();
      expect(h.controller.talking, isNull);
    });

    testWidgets('a very long line at 360x740 and text scale 1.3 does not overflow',
        (tester) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final h = Harness(translation: [
        _seg('$khmerText ' * 30, 'word ' * 60),
      ]);
      h.narrator.canSpeakKhmer = true;
      h.controller.settings.faceToFace = true;
      await h.controller.init();
      await tester.pumpWidget(KhmerTranslatorApp(controller: h.controller));
      await tester.pump();
      await h.controller.start();
      h.capture.chunkController.add(_chunk());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // It opens at its first words.
      for (final e in tester.stateList<ScrollableState>(find.descendant(
          of: find.byType(FaceToFaceView), matching: find.byType(Scrollable)))) {
        expect(e.position.pixels, 0);
      }
      const size = Size(360, 740);
      for (final key in ['talk-english', 'talk-khmer']) {
        final rect = tester.getRect(find.byKey(ValueKey(key)));
        expect(size.contains(rect.topLeft), isTrue, reason: '$key $rect');
        expect(size.contains(rect.bottomRight), isTrue, reason: '$key $rect');
      }
    });
  });

  group('what each half says', () {
    testWidgets('nothing before anyone has spoken', (tester) async {
      await pumpHome(tester, []);
      await openFaceToFace(tester);
      expect(find.textContaining('('), findsNothing);
      expect(find.byKey(const ValueKey('talk-english')), findsOneWidget);
    });

    testWidgets('a missing Khmer translation does not hide the English words', (tester) async {
      await pumpHome(tester, [
        TranslatedSegment(
            speaker: 'NEW1', start: 0, end: 2, khmer: '', english: 'Hello there', fromEnglish: true)
      ]);
      await openFaceToFace(tester);
      expect(find.text('Hello there'), findsOneWidget);
      expect(find.text(TranslatorController.untranslatedCardText), findsOneWidget);
    });

    testWidgets('unclear sound is called unclear on both halves', (tester) async {
      await pumpHome(tester, [_seg('', '')]);
      await openFaceToFace(tester);
      expect(find.text(TranslatorController.notUnderstoodCardText), findsNWidgets(2));
    });

    testWidgets('a refused microphone offers the settings', (tester) async {
      final h = await pumpHome(tester, [_seg(khmerText, 'Hello there')]);
      await openFaceToFace(tester);
      h.capture.permission = false;
      await tester.tap(find.byKey(const ValueKey('talk-english')));
      await tester.pumpAndSettle();
      expect(find.text('Open Settings'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('the English half extras', () {
    testWidgets('the hot message shows and hides', (tester) async {
      // Harness builds its controller without a heat guard, so build one here.
      final capture = FakeCapture();
      final routes = FakeRoutes();
      final narrator = FakeNarrator()..canSpeakKhmer = true;
      final translation = FakeTranslation([_seg(khmerText, 'Hello there')]);
      final heat = HeatGuard();
      final controller = TranslatorController(
        settings: AppSettings.inMemory(),
        capture: capture,
        routes: routes,
        narrator: narrator,
        translationFactory: () => translation,
        setWakelock: (_) async {},
        platform: TargetPlatform.android,
        heat: heat,
      );
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await controller.init();
      await tester.pumpWidget(KhmerTranslatorApp(controller: controller));
      await tester.pump();
      await controller.start();
      capture.chunkController.add(_chunk());
      await tester.pumpAndSettle();
      await openFaceToFace(tester);
      expect(find.text('Phone is hot: using the faster translator'), findsNothing);
      heat.isHot.value = true;
      await tester.pumpAndSettle();
      expect(find.text('Phone is hot: using the faster translator'), findsOneWidget);
      heat.isHot.value = false;
      await tester.pumpAndSettle();
      expect(find.text('Phone is hot: using the faster translator'), findsNothing);
    });

    testWidgets('the Fix button opens the fix screen', (tester) async {
      final h = await pumpHome(tester, [_seg(khmerText, 'Hello there')]);
      await openFaceToFace(tester);
      await tester.tap(find.byKey(const ValueKey('face-fix')));
      await tester.pumpAndSettle();
      expect(h.controller.isFixing, isTrue);
    });
  });

  group('settings', () {
    testWidgets('the Display switch changes the setting', (tester) async {
      final h = await pumpHome(tester, [_seg(khmerText, 'Hello there')]);
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      final tile = find.widgetWithText(SwitchListTile, 'Face-to-face view');
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(h.controller.settings.faceToFace, isTrue);
    });
  });
}
