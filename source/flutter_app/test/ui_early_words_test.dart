import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/translation_types.dart';
import 'package:khmer_translator/audio/audio_chunk.dart';
import 'package:khmer_translator/main.dart';
import 'package:khmer_translator/storage/family_store.dart';

import 'fakes.dart';

AudioChunk _chunk() => AudioChunk(
    samples: Int16List.fromList(List.generate(32000, (i) => (i * 37) % 2000 - 1000)),
    startedAt: DateTime(2026, 1, 1, 10, 30));

void main() {
  test('a pause starts the work early, and more speech cancels it', () async {
    final h = Harness(family: FamilyStore.inMemory());
    await h.controller.init();
    await h.controller.start();
    final chunk = _chunk();
    h.capture.earlyChunkController.add(chunk);
    await pumpEventQueue();
    expect(h.translation.early.single, chunk.toWav());
    expect(h.controller.pendingCount, 0); // nothing on screen until the sentence ends

    h.capture.earlyCancelledController.add(null);
    await pumpEventQueue();
    expect(h.translation.early, hasLength(2));
    expect(h.translation.early.last, isNull);
    await h.controller.stop();
  });

  testWidgets('the English words show while the sentence is translated', (tester) async {
    final h = Harness(
      family: FamilyStore.inMemory(),
      translation: [TranslatedSegment(speaker: 'NEW1', khmer: 'សួស្តី', english: 'Hello there')],
    );
    h.translation.gateTranslations = true;
    await h.controller.init();
    await tester.pumpWidget(KhmerTranslatorApp(controller: h.controller));
    await h.controller.start();

    // Words of a sentence that may still go on are not shown.
    h.translation.partialEnglish.value = 'Hel';
    await tester.pump();
    expect(find.text('Hel…'), findsNothing);

    h.capture.chunkController.add(_chunk());
    await tester.pump();
    await tester.pump();
    expect(find.text('Hel…'), findsOneWidget);
    h.translation.partialEnglish.value = 'Hello';
    await tester.pump();
    expect(find.text('Hello…'), findsOneWidget);
    h.translation.partialEnglish.value = '';
    await tester.pump();
    expect(find.text('Translating…'), findsOneWidget);

    h.translation.pendingTranslations.single.complete();
    await tester.pumpAndSettle();
    expect(find.text('Hello there'), findsOneWidget);
    expect(find.text('Translating…'), findsNothing);
    await h.controller.stop();
    await tester.pumpAndSettle();
  });
}
