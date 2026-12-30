import 'dart:typed_data';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/ondevice/fix_helper.dart';
import 'package:khmer_translator/ai/translation_types.dart';
import 'package:khmer_translator/audio/audio_chunk.dart';
import 'package:khmer_translator/main.dart';
import 'package:khmer_translator/ui/fix_screen.dart';
import 'package:khmer_translator/ui/theme.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

// Khmer words, written as escapes so no literal Khmer letters live in this file.
const khmerWrong = '\u1781\u17BB\u179F'; // "wrong" in Khmer
const khmerNew = '\u1785\u1784\u17BB\u179A\u17B6\u179B'; // a Khmer phrase
const khmerMeaning = '\u179A\u17B8\u1798\u17B6\u1793'; // a Khmer meaning

AudioChunk _chunk() =>
    AudioChunk(samples: Int16List(16000 * 2), startedAt: DateTime(2026, 1, 1, 10, 30));

TranslatedSegment _seg(String khmer, String english, {bool fromEnglish = false}) =>
    TranslatedSegment(speaker: 'NEW1', start: 0, end: 2, khmer: khmer, english: english, fromEnglish: fromEnglish);

void main() {
  /// Pumps the app with [lines] and one captured clip; the last line is newest.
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

  /// Taps "Say it again" on card [card] (0 = said, 1 = meaning), feeds one clip
  /// and closes the mic. [h.translation.heardOnce] decides the answer.
  Future<void> sayAgain(WidgetTester tester, Harness h, {required int card}) async {
    await tester.tap(find.text('Say it again').at(card));
    await tester.pump();
    for (var i = 0; i < 100 && !h.capture.running; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(h.capture.running, isTrue);
    h.capture.chunkController.add(_chunk());
    h.controller.stopSayingAgain();
    await tester.pumpAndSettle();
  }

  /// Types [text] into card [card]'s field and taps Done.
  Future<void> typeInto(WidgetTester tester, Harness h,
      {required int card, required String text, String translation = ''}) async {
    h.translation.textTranslation = translation;
    await tester.tap(find.text('Type').at(card));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), text);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
  }

  FilledButton saveButton(WidgetTester tester) =>
      tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'));

  group('opening the fix screen', () {
    testWidgets('the Fix button is on the newest line only', (tester) async {
      await pumpHome(tester, [_seg(khmerWrong, 'Older words'), _seg(khmerWrong, 'Wrong meaning')]);
      expect(find.text('Fix'), findsOneWidget);
    });

    testWidgets('on a phone a long newest line keeps its Fix button on the screen', (tester) async {
      await pumpHome(
          tester,
          [
            _seg(khmerWrong, 'Older words'),
            _seg('$khmerNew ' * 18, 'Now I am going to say a sentence and see if it translates and then '
                'I am going to say another sentence and maybe even a third sentence', fromEnglish: true),
          ],
          size: const Size(384, 832));
      final list = tester.getRect(find.byType(ListView).first);
      expect(tester.getRect(find.text('Fix')).top, greaterThanOrEqualTo(list.top));
      expect(tester.takeException(), isNull);
    });

    testWidgets('the menu on an older line offers Fix this line', (tester) async {
      final h = await pumpHome(tester, [_seg(khmerWrong, 'Older words'), _seg(khmerWrong, 'Wrong meaning')]);
      await tester.tap(find.byTooltip('Delete or change speaker').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Fix this line'));
      await tester.pumpAndSettle();
      expect(find.text('Fix the line'), findsOneWidget);
      expect(h.controller.isFixing, isTrue);
    });
  });

  group('say it again', () {
    testWidgets('on a Khmer line the said box takes Khmer and an English meaning', (tester) async {
      final h = await pumpHome(tester, [_seg(khmerWrong, 'Wrong meaning')]);
      h.translation.heardOnce =
          const HeardOnce(said: khmerNew, meaning: 'New meaning', fromEnglish: false);
      await tester.tap(find.text('Fix'));
      await tester.pumpAndSettle();
      await sayAgain(tester, h, card: 0);
      expect(find.text(khmerNew), findsOneWidget);
      expect(find.text('New meaning'), findsOneWidget);
      expect(find.text('What it means (English)'), findsOneWidget);
    });

    testWidgets('on a Khmer line the meaning box takes an English meaning', (tester) async {
      final h = await pumpHome(tester, [_seg(khmerWrong, 'Wrong meaning')]);
      h.translation.heardOnce =
          const HeardOnce(said: 'English words', meaning: khmerMeaning, fromEnglish: true);
      await tester.tap(find.text('Fix'));
      await tester.pumpAndSettle();
      await sayAgain(tester, h, card: 1);
      expect(find.text('English words'), findsOneWidget);
      expect(find.text(khmerWrong), findsOneWidget); // the line stays Khmer
      expect(find.text('What it means (English)'), findsOneWidget);
    });

    testWidgets('on a Khmer line the meaning box refuses Khmer', (tester) async {
      final h = await pumpHome(tester, [_seg(khmerWrong, 'Wrong meaning')]);
      h.translation.heardOnce =
          const HeardOnce(said: khmerNew, meaning: 'Other meaning', fromEnglish: false);
      await tester.tap(find.text('Fix'));
      await tester.pumpAndSettle();
      await sayAgain(tester, h, card: 1);
      expect(find.text('That sounded like Khmer. Please say it in English.'), findsOneWidget);
      expect(find.text('Wrong meaning'), findsOneWidget);
      expect(find.text(khmerNew), findsNothing);
    });

    testWidgets('on an English line the said box takes English and a Khmer meaning', (tester) async {
      final h = await pumpHome(tester, [_seg(khmerWrong, 'Wrong words', fromEnglish: true)]);
      h.translation.heardOnce =
          const HeardOnce(said: 'Right words', meaning: khmerMeaning, fromEnglish: true);
      await tester.tap(find.text('Fix'));
      await tester.pumpAndSettle();
      await sayAgain(tester, h, card: 0);
      expect(find.text('Right words'), findsOneWidget);
      expect(find.text(khmerMeaning), findsOneWidget);
      expect(find.text('What it means (Khmer)'), findsOneWidget);
    });

    testWidgets('on an English line the meaning box takes a Khmer meaning', (tester) async {
      final h = await pumpHome(tester, [_seg(khmerWrong, 'Wrong words', fromEnglish: true)]);
      h.translation.heardOnce =
          const HeardOnce(said: khmerNew, meaning: 'English meaning', fromEnglish: false);
      await tester.tap(find.text('Fix'));
      await tester.pumpAndSettle();
      await sayAgain(tester, h, card: 1);
      expect(find.text(khmerNew), findsOneWidget);
      expect(find.text('Wrong words'), findsOneWidget); // the line stays English
      expect(find.text('What it means (Khmer)'), findsOneWidget);
    });
  });

  group('typing', () {
    testWidgets('typing Khmer on a Khmer line fills the said box and translates the meaning', (tester) async {
      final h = await pumpHome(tester, [_seg(khmerWrong, 'Wrong meaning')]);
      await tester.tap(find.text('Fix'));
      await tester.pumpAndSettle();
      await typeInto(tester, h, card: 0, text: khmerNew, translation: 'English meaning');
      expect(find.text(khmerNew), findsOneWidget);
      expect(find.text('English meaning'), findsOneWidget);
    });

    testWidgets('typing Khmer on an English line fills the meaning box', (tester) async {
      final h = await pumpHome(tester, [_seg(khmerWrong, 'Wrong words', fromEnglish: true)]);
      await tester.tap(find.text('Fix'));
      await tester.pumpAndSettle();
      await typeInto(tester, h, card: 1, text: khmerMeaning);
      expect(find.text(khmerMeaning), findsOneWidget);
      expect(find.text('Wrong words'), findsOneWidget);
      expect(find.text('What they said (English)'), findsOneWidget);
    });

    testWidgets('English typed on a Khmer line is refused with a message', (tester) async {
      final h = await pumpHome(tester, [_seg(khmerWrong, 'Wrong meaning')]);
      await tester.tap(find.text('Fix'));
      await tester.pumpAndSettle();
      await typeInto(tester, h, card: 0, text: 'Hello there');
      expect(find.text('That looks like English. Please type it in Khmer.'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text(khmerWrong), findsOneWidget); // the line did not change
    });

    testWidgets('a typed meaning survives a new hearing', (tester) async {
      final h = await pumpHome(tester, [_seg(khmerWrong, 'Wrong meaning')]);
      h.translation.heardOnce =
          const HeardOnce(said: khmerNew, meaning: 'Other meaning', fromEnglish: false);
      await tester.tap(find.text('Fix'));
      await tester.pumpAndSettle();
      await typeInto(tester, h, card: 1, text: 'My own meaning');
      await sayAgain(tester, h, card: 0);
      expect(find.text(khmerNew), findsOneWidget);
      expect(find.text('My own meaning'), findsOneWidget); // the given meaning stays
      expect(find.text('Other meaning'), findsNothing);
    });

    testWidgets('Khmer check: Khmer typed on an English line is refused with a message', (tester) async {
      final h = await pumpHome(tester, [_seg(khmerWrong, 'Wrong words', fromEnglish: true)]);
      await tester.tap(find.text('Fix'));
      await tester.pumpAndSettle();
      await typeInto(tester, h, card: 0, text: khmerNew);
      expect(find.text('That looks like Khmer. Please type it in English.'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Wrong words'), findsOneWidget); // the line did not change
    });

    testWidgets('an unclear line accepts English and becomes an English line', (tester) async {
      final h = await pumpHome(tester, [_seg('', '')]);
      expect(find.text('(Unclear)'), findsOneWidget);
      await tester.tap(find.text('Fix'));
      await tester.pumpAndSettle();
      await typeInto(tester, h, card: 0, text: 'Hello there', translation: khmerMeaning);
      expect(find.text('Hello there'), findsOneWidget);
      expect(find.text(khmerMeaning), findsOneWidget);
      expect(find.text('What they said (English)'), findsOneWidget);
    });

    testWidgets('a message shows only in its own card', (tester) async {
      final h = await pumpHome(tester, [_seg(khmerWrong, 'Wrong meaning')]);
      await tester.tap(find.text('Fix'));
      await tester.pumpAndSettle();
      await typeInto(tester, h, card: 0, text: 'Hello there');
      expect(find.text('That looks like English. Please type it in Khmer.'), findsOneWidget);
      // The meaning card still shows its own text, not the message.
      expect(find.text('Wrong meaning'), findsOneWidget);
    });

    testWidgets('Save and the other card are off while typing', (tester) async {
      await pumpHome(tester, [_seg(khmerWrong, 'Wrong meaning')]);
      await tester.tap(find.text('Fix'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Type').first);
      await tester.pumpAndSettle();
      expect(saveButton(tester).onPressed, isNull);
      // The other card's buttons are disabled while this card is typed in.
      final otherSayAgain =
          tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Say it again'));
      expect(otherSayAgain.onPressed, isNull);
    });

    testWidgets('Cancel changes nothing', (tester) async {
      await pumpHome(tester, [_seg(khmerWrong, 'Wrong meaning')]);
      await tester.tap(find.text('Fix'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Type').first);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Something new');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(find.text(khmerWrong), findsOneWidget);
      expect(find.text('Something new'), findsNothing);
    });

    testWidgets('Save is off at first', (tester) async {
      await pumpHome(tester, [_seg(khmerWrong, 'Wrong meaning')]);
      await tester.tap(find.text('Fix'));
      await tester.pumpAndSettle();
      expect(saveButton(tester).onPressed, isNull);
    });
  });

  group('nothing heard', () {
    testWidgets('a failed hearing shows a message on its card', (tester) async {
      final h = await pumpHome(tester, [_seg(khmerWrong, 'Wrong meaning')]);
      h.translation.heardOnce = null;
      await tester.tap(find.text('Fix'));
      await tester.pumpAndSettle();
      await sayAgain(tester, h, card: 0);
      expect(find.text("I didn't catch that. Please try again."), findsOneWidget);
      expect(find.text(khmerWrong), findsOneWidget); // the line did not change
    });
  });

  group('saving', () {
    testWidgets('Save puts the fix on the line and Undo takes it back', (tester) async {
      final h = await pumpHome(tester, [_seg(khmerWrong, 'Wrong meaning')]);
      await tester.tap(find.text('Fix'));
      await tester.pumpAndSettle();
      await typeInto(tester, h, card: 0, text: khmerNew, translation: 'New meaning');
      expect(saveButton(tester).onPressed, isNotNull);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      final line = h.controller.utterances.single;
      expect(line.khmer, khmerNew);
      expect(line.english, 'New meaning');
      expect(line.fixed, isTrue);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      final undone = h.controller.utterances.single;
      expect(undone.khmer, khmerWrong);
      expect(undone.english, 'Wrong meaning');
      expect(undone.fixed, isFalse);
    });

    testWidgets('the Fixed message is readable and leaves by itself', (tester) async {
      final h = await pumpHome(tester, [_seg(khmerWrong, 'Wrong meaning')]);
      await tester.tap(find.text('Fix'));
      await tester.pumpAndSettle();
      await typeInto(tester, h, card: 1, text: 'New meaning');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      final undo = tester.renderObject<RenderParagraph>(
          find.descendant(of: find.byType(SnackBarAction), matching: find.byType(RichText)));
      expect(undo.text.style!.color, AppColors.accent);
      await tester.pump(const Duration(seconds: 7));
      await tester.pumpAndSettle();
      expect(find.text('Fixed'), findsNothing);
      expect(h.controller.utterances.single.fixed, isTrue);
    });

    testWidgets('back saves nothing and ends the fix', (tester) async {
      final h = await pumpHome(tester, [_seg(khmerWrong, 'Wrong meaning')]);
      await tester.tap(find.text('Fix'));
      await tester.pumpAndSettle();
      await typeInto(tester, h, card: 1, text: khmerMeaning);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      final line = h.controller.utterances.single;
      expect(line.khmer, khmerWrong);
      expect(line.english, 'Wrong meaning');
      expect(line.fixed, isFalse);
      expect(h.controller.isFixing, isFalse);
      expect(h.controller.isListening, isTrue); // listening goes on
    });

    testWidgets('a corrected line shows Fixed by you', (tester) async {
      final h = await pumpHome(tester, [_seg(khmerWrong, 'Wrong meaning')]);
      await tester.tap(find.text('Fix'));
      await tester.pumpAndSettle();
      await typeInto(tester, h, card: 0, text: khmerNew, translation: 'New meaning');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Fixed by you'), findsOneWidget);
    });
  });

  group('layout', () {
    testWidgets('the fix screen does not overflow at 1000x600, 360x640 or text scale 1.5', (tester) async {
      final h = await pumpHome(tester, [_seg(khmerWrong, 'Wrong meaning')]);
      final u = h.controller.utterances.single;
      for (final size in [const Size(1000, 600), const Size(360, 640)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(MaterialApp(home: FixScreen(controller: h.controller, utterance: u)));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(MaterialApp(home: FixScreen(controller: h.controller, utterance: u)));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}