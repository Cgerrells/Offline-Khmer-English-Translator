import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Column, MaterialApp, Scaffold, SelectableText, Size;
import 'package:khmer_translator/ai/speaker_registry.dart';
import 'package:khmer_translator/ai/translation_types.dart';
import 'package:khmer_translator/app/translator_controller.dart';
import 'package:khmer_translator/audio/audio_chunk.dart';
import 'package:khmer_translator/main.dart';
import 'package:khmer_translator/ui/widgets.dart';

import 'fakes.dart';

AudioChunk _chunk() => AudioChunk(samples: Int16List(16000 * 2), startedAt: DateTime(2026, 1, 1, 10, 30));

/// A 200-character English sentence.
final String longLine = 'The market by the river was alive with colour and sound this morning, '
    'with vendors calling out prices, children weaving between the stalls, and the smell of '
    'grilled fish drifting along the whole row of boats moored there.';

Speaker _speaker(String id, String name) => Speaker(
      id: id,
      name: name,
      colorIndex: 0,
      voiceIndex: 0,
      referenceSamples: Int16List(1600),
      lastHeard: DateTime(2026, 1, 1, 10, 30),
    );

void main() {
  late WidgetTester wt;

  group('newestTextSize', () {
    test('steps by length on a wide screen', () {
      expect(newestTextSize(1, 1333), 60);
      expect(newestTextSize(40, 1333), 60);
      expect(newestTextSize(41, 1333), 48);
      expect(newestTextSize(80, 1333), 48);
      expect(newestTextSize(81, 1333), 38);
      expect(newestTextSize(140, 1333), 38);
      expect(newestTextSize(141, 1333), 30);
      expect(newestTextSize(200, 1333), 30);
    });

    test('narrow screens scale down', () {
      expect(newestTextSize(10, 899), closeTo(51, 0.001)); // 60 * 0.85
      expect(newestTextSize(10, 900), 60);
      expect(newestTextSize(10, 599), closeTo(30.6, 0.001)); // 60 * 0.85 * 0.6
      expect(newestTextSize(10, 600), closeTo(51, 0.001)); // 60 * 0.85
    });

    test('Khmer uses 0.72 and never drops under 24', () {
      expect(newestTextSize(10, 1333, khmer: true), closeTo(43.2, 0.001)); // 60 * 0.72
      expect(newestTextSize(200, 1333, khmer: true), closeTo(24, 0.001)); // 30 * 0.72 -> 24
      expect(newestTextSize(200, 360, khmer: true), 24);
    });
  });

  group('transcript lines', () {
    /// Pumps the app with [translation] and one captured clip.
    Future<Harness> pumpHome(
      WidgetTester tester, {
      required List<TranslatedSegment> translation,
      Size size = const Size(400, 800),
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final h = Harness(translation: translation);
      h.narrator.canSpeakKhmer = true;
      h.narrator.holdLines = true; // the line stays "being played" until finishAll
      await h.controller.init();
      await tester.pumpWidget(KhmerTranslatorApp(controller: h.controller));
      await tester.pump();
      await h.controller.start();
      h.capture.chunkController.add(_chunk());
      await tester.pumpAndSettle();
      return h;
    }

    double mainFontSize(String text) {
      final widget = wt.widget<SelectableText>(
        find.byWidgetPredicate((w) => w is SelectableText && w.data == text),
      );
      return widget.style!.fontSize!;
    }

    testWidgets('a 200-character newest line does not overflow at 360 or 1333 wide', (tester) async {
      wt = tester;
      for (final width in [360.0, 1333.0]) {
        tester.view.physicalSize = Size(width, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: UtteranceCard(
                utterance: Utterance(
                  id: 1,
                  speakerId: 'S1',
                  khmer: 'សួស្តី',
                  english: longLine,
                  time: DateTime(2026, 1, 1, 10, 30),
                ),
                speaker: _speaker('S1', 'Sokha'),
                showKhmer: true,
                newest: true,
                onTapSpeaker: (_) {},
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text(longLine), findsOneWidget);
        expect(mainFontSize(longLine), newestTextSize(longLine.length, width));
      }
    });

    testWidgets('the newest line is larger than an older one', (tester) async {
      wt = tester;
      tester.view.physicalSize = const Size(1333, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                UtteranceCard(
                  utterance: Utterance(
                    id: 1,
                    speakerId: 'S1',
                    khmer: '',
                    english: 'Older line',
                    time: DateTime(2026, 1, 1, 10, 30),
                  ),
                  speaker: _speaker('S1', 'Sokha'),
                  showKhmer: true,
                  onTapSpeaker: (_) {},
                ),
                UtteranceCard(
                  utterance: Utterance(
                    id: 2,
                    speakerId: 'S1',
                    khmer: '',
                    english: 'Newest line here',
                    time: DateTime(2026, 1, 1, 10, 31),
                  ),
                  speaker: _speaker('S1', 'Sokha'),
                  showKhmer: true,
                  newest: true,
                  onTapSpeaker: (_) {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Older line'), findsOneWidget);
      expect(find.text('Newest line here'), findsOneWidget);
      expect(mainFontSize('Newest line here'), 60);
      expect(mainFontSize('Older line'), 24);
      expect(mainFontSize('Newest line here'), greaterThan(mainFontSize('Older line')));
    });

    testWidgets('tapping the name opens the speaker sheet; play reads the line aloud', (tester) async {
      wt = tester;
      final h = await pumpHome(tester, translation: [
        TranslatedSegment(speaker: 'NEW1', start: 0, end: 2, khmer: 'សួស្តី', english: 'Hello there'),
      ]);
      // The name tap still opens the rename sheet.
      await tester.tap(find.text('Speaker 1'));
      await tester.pumpAndSettle();
      expect(find.text('Used in the transcript and when announcing who is speaking.'), findsOneWidget);
      await tester.tap(find.text('Cancel').first);
      await tester.pumpAndSettle();

      // The play button still reads the line aloud.
      await tester.tap(find.byTooltip('Play translation'));
      await tester.pumpAndSettle();
      expect(h.controller.playingUtteranceId, h.controller.utterances.single.id);
      expect(h.narrator.spoken, ['Hello there']);
      expect(find.byTooltip('Stop'), findsOneWidget);
      await tester.tap(find.byTooltip('Stop'));
      await tester.pumpAndSettle();
      expect(h.controller.playingUtteranceId, isNull);
      await h.controller.stop();
    });
  });
}