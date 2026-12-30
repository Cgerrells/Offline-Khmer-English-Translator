import 'dart:typed_data';

import 'package:flutter/widgets.dart' show ListView;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Size;
import 'package:khmer_translator/ai/translation_types.dart';
import 'package:khmer_translator/audio/audio_chunk.dart';
import 'package:khmer_translator/main.dart';
import 'package:khmer_translator/storage/family_store.dart';
import 'package:khmer_translator/ui/widgets.dart';

import 'fakes.dart';

AudioChunk _chunk([int seconds = 2]) =>
    AudioChunk(samples: Int16List(16000 * seconds), startedAt: DateTime(2026, 1, 1, 10, 30));

TranslatedSegment _line(String speaker, String english) =>
    TranslatedSegment(speaker: speaker, start: 0, end: 2, khmer: '', english: english);

/// Builds [count] distinct lines, newest last.
List<TranslatedSegment> _many(int count) =>
    [for (var i = 0; i < count; i++) _line('NEW1', 'Line number $i')];

void main() {
  late WidgetTester wt;

  /// Pumps the home screen at 400x800 with [lines] already translated.
  Future<Harness> pumpHome(
    WidgetTester tester, {
    required List<TranslatedSegment> lines,
    FamilyStore? family,
    IdentifyResult identifyResult = const IdentifyResult(null, MatchConfidence.low),
  }) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final h = Harness(translation: lines, family: family);
    h.translation.identifyResult = identifyResult;
    await h.controller.init();
    await tester.pumpWidget(KhmerTranslatorApp(controller: h.controller));
    await tester.pump();
    await h.controller.start();
    h.capture.chunkController.add(_chunk());
    await tester.pumpAndSettle();
    return h;
  }

  /// Feeds one more translated clip and lets everything settle.
  Future<void> feed(Harness h, WidgetTester tester, List<TranslatedSegment> segments) async {
    h.translation.result = segments;
    h.capture.chunkController.add(_chunk());
    await tester.pumpAndSettle();
  }

  /// True when [finder]'s widget is fully inside the 400x800 screen.
  bool onScreen(Finder finder) {
    final rect = wt.getRect(finder);
    return rect.top >= 0 && rect.bottom <= 800 && rect.left >= 0 && rect.right <= 400;
  }

  testWidgets('a 300-line conversation builds only the visible cards', (tester) async {
    wt = tester;
    final h = await pumpHome(tester, lines: _many(300));
    expect(h.controller.utterances, hasLength(300));
    expect(find.byType(UtteranceCard, skipOffstage: false), findsWidgets);
    expect(find.byType(UtteranceCard, skipOffstage: false).evaluate().length, lessThan(40));
    await h.controller.stop();
  });

  testWidgets('the newest line is visible at the bottom', (tester) async {
    wt = tester;
    final h = await pumpHome(tester, lines: _many(300));
    final newest = find.text('Line number 299');
    expect(newest, findsOneWidget);
    expect(onScreen(newest), isTrue);
    // Older lines stay off the screen.
    expect(find.text('Line number 0'), findsNothing);
    await h.controller.stop();
  });

  testWidgets('a new line while scrolled up returns to the newest', (tester) async {
    wt = tester;
    final h = await pumpHome(tester, lines: _many(300));
    // Scroll up so the newest line leaves the screen.
    await wt.drag(find.byType(ListView), const Offset(0, 400));
    await tester.pumpAndSettle();
    expect(find.text('Line number 299'), findsNothing);

    await feed(h, tester, [_line('NEW1', 'Line number 300')]);
    expect(h.controller.utterances, hasLength(301));
    final newest = find.text('Line number 300');
    expect(newest, findsOneWidget);
    expect(onScreen(newest), isTrue);
    await h.controller.stop();
  });

  testWidgets('a line on screen keeps its state when a new one arrives', (tester) async {
    wt = tester;
    final h = await pumpHome(tester, lines: _many(300));
    final before = tester.element(find.text('Line number 297'));
    await feed(h, tester, [_line('NEW1', 'Line number 300')]);
    expect(tester.element(find.text('Line number 297')), same(before));
    await h.controller.stop();
  });

  testWidgets('confirming scrolls to the prompt card at the very top', (tester) async {
    wt = tester;
    final family = FamilyStore.inMemory();
    await family.add(name: 'Mom', sample: Int16List(16000 * 3), voiceIndex: 2);
    // The only awaiting speaker's first line is the very first of 300.
    final lines = <TranslatedSegment>[
      _line('NEW1', 'First line'),
      for (var i = 1; i < 300; i++) _line('NEW1', 'Line number $i'),
    ];
    final h = await pumpHome(
      tester,
      lines: lines,
      family: family,
      identifyResult: const IdentifyResult('P1', MatchConfidence.medium),
    );
    expect(h.controller.recognizer.awaiting, ['S1']);
    expect(find.text('1 person to confirm'), findsNothing); // row says more
    expect(find.text('1 person to confirm ›'), findsOneWidget);
    // The prompt card is far above the screen.
    expect(find.text('Is this Mom?'), findsNothing);

    await tester.tap(find.text('1 person to confirm ›'));
    await tester.pumpAndSettle();

    // The card with the prompt is built and visible.
    expect(find.text('Is this Mom?'), findsOneWidget);
    expect(onScreen(find.text('Is this Mom?')), isTrue);
    expect(find.text('First line'), findsOneWidget);
    await h.controller.stop();
  });

  testWidgets('two short lines start at the top of the transcript area', (tester) async {
    wt = tester;
    final h = await pumpHome(tester, lines: [
      _line('NEW1', 'First short line'),
      _line('NEW1', 'Second short line'),
    ]);
    final first = tester.getRect(find.text('First short line'));
    final second = tester.getRect(find.text('Second short line'));
    expect(second.top, greaterThan(first.bottom));
    // The transcript area starts below the top bar; the lines hug its top, not the bottom.
    expect(first.top, lessThan(200));
    expect(first.top, greaterThan(0));
    await h.controller.stop();
  });
}