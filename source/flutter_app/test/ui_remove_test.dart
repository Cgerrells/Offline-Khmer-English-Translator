import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Size;
import 'package:khmer_translator/ai/translation_types.dart';
import 'package:khmer_translator/audio/audio_chunk.dart';
import 'package:khmer_translator/main.dart';
import 'package:khmer_translator/storage/family_store.dart';

import 'fakes.dart';

AudioChunk _chunk({int seed = 37}) =>
    AudioChunk(samples: Int16List.fromList(List.generate(32000, (i) => (i * seed) % 2000 - 1000)), startedAt: DateTime(2026, 1, 1, 10, 30));

void main() {
  /// Pumps the app with [translation] and one captured clip.
  Future<Harness> pumpHome(
    WidgetTester tester, {
    required List<TranslatedSegment> translation,
    bool withMe = false,
    Size size = const Size(400, 800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final family = FamilyStore.inMemory();
    if (withMe) await family.setMe(Int16List(1600));
    final h = Harness(translation: translation, family: family);
    await h.controller.init();
    await tester.pumpWidget(KhmerTranslatorApp(controller: h.controller));
    await tester.pump();
    await h.controller.start();
    h.capture.chunkController.add(_chunk());
    await tester.pumpAndSettle();
    return h;
  }

  testWidgets('a message can be deleted, and Undo brings it back', (tester) async {
    final h = await pumpHome(tester, translation: [
      TranslatedSegment(speaker: 'NEW1', start: 0, end: 2, khmer: 'សួស្តី', english: 'Hello there'),
    ]);
    expect(h.controller.utterances, hasLength(1));

    await tester.tap(find.byTooltip('Delete or change speaker'));
    await tester.pumpAndSettle();
    expect(find.text('Delete message'), findsOneWidget);
    expect(find.text('Change speaker'), findsOneWidget);

    await tester.tap(find.text('Delete message'));
    await tester.pumpAndSettle();
    expect(h.controller.utterances, isEmpty);
    expect(find.text('Message deleted'), findsOneWidget);

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(h.controller.utterances, hasLength(1));
    expect(find.text('Hello there'), findsOneWidget);
    await h.controller.stop();
  });

  testWidgets('the sheet removes a speaker and their messages', (tester) async {
    final h = await pumpHome(tester, translation: [
      TranslatedSegment(speaker: 'NEW1', start: 0, end: 2, khmer: 'សួស្តី', english: 'Hello there'),
      TranslatedSegment(speaker: 'NEW1', start: 2, end: 4, khmer: 'លាងជើង', english: 'Goodbye then'),
    ]);
    final speakerId = h.controller.utterances.first.speakerId;
    expect(h.controller.lineCount(speakerId), 2);

    await tester.tap(find.text('Speaker 1').first);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Remove speaker and their messages'));
    await tester.tap(find.text('Remove speaker and their messages'));
    await tester.pumpAndSettle();
    expect(find.textContaining('2 messages'), findsOneWidget);

    await tester.tap(find.text('Remove').last);
    await tester.pumpAndSettle();
    expect(h.controller.speaker(speakerId), isNull);
    expect(h.controller.utterances, isEmpty);
    await h.controller.stop();
  });

  testWidgets('settings removes unnamed speakers after confirming', (tester) async {
    final h = await pumpHome(tester, translation: [
      TranslatedSegment(speaker: 'NEW1', start: 0, end: 2, khmer: 'សួស្តី', english: 'Hello there'),
      TranslatedSegment(speaker: 'NEW2', start: 2, end: 4, khmer: 'លាងជើង', english: 'Goodbye then'),
    ]);
    expect(h.controller.unnamedSpeakers, hasLength(2));

    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Remove unnamed speakers'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove unnamed speakers'));
    await tester.pumpAndSettle();
    expect(find.textContaining('2 unnamed speakers'), findsOneWidget);
    expect(find.textContaining('2 messages'), findsOneWidget);

    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(h.controller.unnamedSpeakers, isEmpty);
    expect(h.controller.utterances, isEmpty);
    await h.controller.stop();
  });

  testWidgets('the me speaker has no remove button in the sheet', (tester) async {
    final h = await pumpHome(
      tester,
      withMe: true,
      translation: [
        TranslatedSegment(speaker: 'S0', start: 0, end: 2, khmer: 'សួស្តី', english: 'Hello there'),
      ],
    );
    final meId = h.controller.speakers.meSpeakerId;
    expect(meId, isNotNull);

    await tester.tap(find.text('Me'));
    await tester.pumpAndSettle();
    expect(find.text('Remove speaker and their messages'), findsNothing);
    await tester.tap(find.text('Cancel').first);
    await tester.pumpAndSettle();
    await h.controller.stop();
  });
}