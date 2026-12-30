import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/translation_types.dart';
import 'package:khmer_translator/audio/audio_chunk.dart';
import 'package:khmer_translator/main.dart';
import 'package:khmer_translator/storage/correction_store.dart';
import 'package:khmer_translator/ui/learned_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

// Khmer words, written as escapes so no literal Khmer letters live in this file.
const khmerSaid = '\u1781\u17BB\u179F'; // a Khmer sentence
const khmerMeaning = '\u179A\u17B8\u1798\u17B6\u1793'; // a Khmer meaning

AudioChunk _chunk() =>
    AudioChunk(samples: Int16List(16000 * 2), startedAt: DateTime(2026, 1, 1, 10, 30));

TranslatedSegment _seg(String khmer, String english) =>
    TranslatedSegment(speaker: 'NEW1', start: 0, end: 2, khmer: khmer, english: english);

void main() {
  /// Pumps the app with [store] attached and opens the learned screen.
  Future<(WidgetTester, Harness, CorrectionStore)> pumpLearned(
    WidgetTester tester, {
    List<TranslatedSegment> lines = const [],
  }) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = CorrectionStore.inMemory();
    final h = Harness(translation: lines, corrections: store);
    await h.controller.init();
    await tester.pumpWidget(KhmerTranslatorApp(controller: h.controller));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    // The tile sits in the Conversation section, below the fold on a small phone.
    await tester.ensureVisible(find.text("What I've learned"));
    await tester.pumpAndSettle();
    await tester.tap(find.text("What I've learned"));
    await tester.pumpAndSettle();
    return (tester, h, store);
  }

  /// Remembers [count] Khmer fixes; the last one is newest.
  void addFixes(CorrectionStore store, int count, {bool fromEnglish = false}) {
    for (var i = 0; i < count; i++) {
      store.remember(
        said: fromEnglish ? 'line $i' : khmerSaid,
        meaning: fromEnglish ? khmerMeaning : 'meaning $i',
        fromEnglish: fromEnglish,
      );
    }
  }

  group('the learned screen', () {
    testWidgets('shows newest first with said, meaning and use counts', (tester) async {
      final (_, _, store) = await pumpLearned(tester);
      store.remember(said: 'old line', meaning: 'old meaning', fromEnglish: true);
      store.countUse('old line', fromEnglish: true);
      store.countUse('old line', fromEnglish: true);
      store.countUse('old line', fromEnglish: true);
      store.remember(said: khmerSaid, meaning: khmerMeaning, fromEnglish: false);
      store.countUse(khmerSaid, fromEnglish: false);
      store.remember(said: 'fresh line', meaning: 'fresh meaning', fromEnglish: true);
      await tester.pumpAndSettle();

      final titles = tester.widgetList<ListTile>(find.byType(ListTile))
          .map((t) => (t.title as Text).data)
          .toList();
      expect(titles, ['fresh line', khmerSaid, 'old line']);
      expect(find.textContaining('Used 3 times'), findsOneWidget);
      expect(find.textContaining('Used once'), findsOneWidget);
      expect(find.textContaining('Not used yet'), findsOneWidget);
      expect(find.textContaining(khmerMeaning), findsWidgets);
    });

    testWidgets('the line at the top explains where fixes stay', (tester) async {
      final (_, _, store) = await pumpLearned(tester);
      store.remember(said: 'a line', meaning: 'a meaning', fromEnglish: true);
      await tester.pumpAndSettle();
      expect(
        find.text("These stay on this device. A line's kept sound is deleted with its fix."),
        findsOneWidget,
      );
    });

    testWidgets('empty list says nothing yet', (tester) async {
      final (_, _, _) = await pumpLearned(tester);
      expect(find.text('Nothing yet. Tap Fix on a line to teach me.'), findsOneWidget);
    });

    testWidgets('tapping a row changes the meaning', (tester) async {
      final (_, _, store) = await pumpLearned(tester);
      store.remember(said: 'a line', meaning: 'old meaning', fromEnglish: false);
      await tester.pumpAndSettle();

      await tester.tap(find.text('a line'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'new meaning');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(store.all.single.meaning, 'new meaning');
      expect(find.textContaining('new meaning'), findsOneWidget);
    });

    testWidgets('a blank meaning is refused', (tester) async {
      final (_, _, store) = await pumpLearned(tester);
      store.remember(said: 'a line', meaning: 'old meaning', fromEnglish: true);
      await tester.pumpAndSettle();

      await tester.tap(find.text('a line'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '   ');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(find.text('Please type a meaning.'), findsOneWidget);
      expect(store.all.single.meaning, 'old meaning');
    });

    testWidgets('an English fix needs a Khmer meaning', (tester) async {
      final (_, _, store) = await pumpLearned(tester);
      store.remember(said: 'a line', meaning: 'old meaning', fromEnglish: true);
      await tester.pumpAndSettle();

      await tester.tap(find.text('a line'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'plain english');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Please type it in Khmer.'), findsOneWidget);

      await tester.enterText(find.byType(TextField), khmerMeaning);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(store.all.single.meaning, khmerMeaning);
    });

    testWidgets('a Khmer fix needs an English meaning', (tester) async {
      final (_, _, store) = await pumpLearned(tester);
      store.remember(said: khmerSaid, meaning: 'old meaning', fromEnglish: false);
      await tester.pumpAndSettle();

      await tester.tap(find.text(khmerSaid));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), khmerMeaning);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Please type it in English.'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'new meaning');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(store.all.single.meaning, 'new meaning');
    });

    testWidgets('the bin deletes the fix and Undo restores it', (tester) async {
      final (_, _, store) = await pumpLearned(tester);
      final fix = store.remember(said: 'a line', meaning: 'a meaning', fromEnglish: true)!.added;
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Delete'));
      await tester.pumpAndSettle();
      expect(store.all, isEmpty);
      expect(find.text('Deleted'), findsOneWidget);

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(store.all.single.id, fix.id);
      expect(find.text('a line'), findsOneWidget);
    });

    testWidgets('Forget all asks first, then empties the list', (tester) async {
      final (_, _, store) = await pumpLearned(tester);
      addFixes(store, 2, fromEnglish: true);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Forget all').first);
      await tester.pumpAndSettle();
      expect(find.text("Forget everything I've learned? This can't be undone."), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(store.all, hasLength(2));

      await tester.tap(find.text('Forget all').first);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Forget all').last);
      await tester.pumpAndSettle();
      expect(store.all, isEmpty);
      expect(find.text('Nothing yet. Tap Fix on a line to teach me.'), findsOneWidget);
    });

    testWidgets('Forget all is off when the list is empty', (tester) async {
      final (_, _, _) = await pumpLearned(tester);
      final button = tester.widget<TextButton>(find.widgetWithText(TextButton, 'Forget all'));
      expect(button.onPressed, isNull);
    });

    testWidgets('2,000 fixes scroll well in a lazy list', (tester) async {
      final (_, _, store) = await pumpLearned(tester);
      for (var i = 0; i < 2000; i++) {
        store.remember(said: 'line $i', meaning: 'meaning $i', fromEnglish: true);
      }
      await tester.pumpAndSettle();

      expect(find.byType(ListView), findsOneWidget);
      // Only the visible rows are built, not all 2,000.
      expect(find.byType(ListTile).evaluate().length, lessThan(100));
      expect(find.text('line 1999'), findsOneWidget);

      await tester.fling(find.byType(ListView), const Offset(0, -5000), 2000);
      await tester.pumpAndSettle();
      expect(find.text('line 1999'), findsNothing);
      expect(find.textContaining('line 19'), findsWidgets);
    });
  });

  group('the settings tile', () {
    testWidgets('shows the number of fixes before Clear conversation', (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final store = CorrectionStore.inMemory();
      final h = Harness(corrections: store);
      await h.controller.init();
      await tester.pumpWidget(KhmerTranslatorApp(controller: h.controller));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();

      store.remember(said: 'a line', meaning: 'a meaning', fromEnglish: true);
      store.remember(said: 'b line', meaning: 'b meaning', fromEnglish: true);
      await tester.pumpAndSettle();

      final tile = find.widgetWithText(ListTile, "What I've learned");
      expect(tile, findsOneWidget);
      expect(find.text('2 fixes'), findsOneWidget);
      // Before "Clear conversation" in the Conversation section.
      final tiles = tester.widgetList<ListTile>(find.byType(ListTile)).toList();
      final learned = tiles.indexWhere((t) => (t.title as Text?)?.data == "What I've learned");
      final clear = tiles.indexWhere((t) => (t.title as Text?)?.data == 'Clear conversation');
      expect(learned, isNonNegative);
      expect(learned, lessThan(clear));
    });

    testWidgets('is hidden when there is no correction store', (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final h = Harness();
      await h.controller.init();
      await tester.pumpWidget(KhmerTranslatorApp(controller: h.controller));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(find.text("What I've learned"), findsNothing);
    });

    testWidgets('clearing the conversation leaves the learned list', (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final store = CorrectionStore.inMemory();
      final h = Harness(
        translation: [_seg(khmerSaid, 'Hello there')],
        corrections: store,
      );
      await h.controller.init();
      await tester.pumpWidget(KhmerTranslatorApp(controller: h.controller));
      await tester.pumpAndSettle();
      await h.controller.start();
      h.capture.chunkController.add(_chunk());
      await tester.pumpAndSettle();
      expect(find.text('Hello there'), findsOneWidget);

      store.remember(said: 'a line', meaning: 'a meaning', fromEnglish: true);

      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Clear conversation'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clear conversation'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'This deletes the saved conversation. Saved family names, voices and your fixes are kept.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Clear conversation').last);
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text("What I've learned"));
      await tester.pumpAndSettle();
      await tester.tap(find.text("What I've learned"));
      await tester.pumpAndSettle();
      expect(find.text('a line'), findsOneWidget);
      expect(find.textContaining('a meaning'), findsOneWidget);
    });
  });

  testWidgets('LearnedScreen.open pushes the screen', (tester) async {
    // The screen is a plain route; opening it needs a navigator.
    final store = CorrectionStore.inMemory();
    store.remember(said: 'a line', meaning: 'a meaning', fromEnglish: true);
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => LearnedScreen.open(context, store),
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text("What I've learned"), findsOneWidget);
    expect(find.text('a line'), findsOneWidget);
  });
}
