import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/translation_types.dart';
import 'package:khmer_translator/app/family_recognizer.dart';
import 'package:khmer_translator/audio/audio_chunk.dart';
import 'package:khmer_translator/storage/conversation_store.dart';
import 'package:khmer_translator/storage/family_store.dart';

import 'fakes.dart';

Int16List _voice(double seconds, int seed) =>
    Int16List.fromList(List.generate((seconds * 16000).round(), (i) => (i * seed) % 2000 - 1000));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late ConversationStore store;
  late File file;
  final harnesses = <Harness>[];

  setUp(() {
    dir = Directory.systemTemp.createTempSync('app_saved_conversation_test');
    file = File('${dir.path}${Platform.pathSeparator}conversation.json');
    store = ConversationStore(file: file);
  });

  tearDown(() {
    for (final h in harnesses) {
      h.controller.dispose();
    }
    harnesses.clear();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<Harness> open({FamilyStore? family}) async {
    final h = Harness(
      family: family ?? FamilyStore.inMemory(),
      conversation: store,
      saved: await store.read(),
    );
    harnesses.add(h);
    await h.controller.init();
    await h.controller.start();
    return h;
  }

  Future<void> say(Harness h, String speaker, String english, {int seed = 37}) async {
    h.translation.result = [TranslatedSegment(speaker: speaker, khmer: '', english: english)];
    h.capture.chunkController.add(AudioChunk(samples: _voice(2, seed), startedAt: DateTime.now()));
    await pumpEventQueue();
  }

  test('lines and names come back in a second controller', () async {
    final h1 = await open();
    await say(h1, 'NEW1', 'One');
    await h1.controller.renameSpeaker('S1', 'Dara', remember: false);
    await h1.controller.saveNow();
    harnesses.remove(h1);
    h1.controller.dispose();

    final h2 = await open();
    expect(h2.controller.utterances, hasLength(1));
    expect(h2.controller.utterances.single.english, 'One');
    expect(h2.controller.speaker('S1')?.name, 'Dara');
    expect(h2.controller.utterances.single.speakerId, 'S1');
  });

  test('a change is saved a moment after it happens', () async {
    final h = await open();
    await say(h, 'NEW1', 'One');
    expect(file.existsSync(), isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 1300));
    expect(file.existsSync(), isTrue);
    final saved = await store.read();
    expect(saved?.lines.single.english, 'One');
  });

  test('a line said after reopening gets the next speaker number and goes below the old lines', () async {
    final h1 = await open();
    await say(h1, 'NEW1', 'One');
    await h1.controller.saveNow();
    harnesses.remove(h1);
    h1.controller.dispose();

    final h2 = await open();
    await say(h2, 'NEW1', 'Two');
    expect([for (final u in h2.controller.utterances) u.english], ['One', 'Two']);
    expect(h2.controller.utterances[1].speakerId, 'S2');
    expect(h2.controller.speaker('S2')?.name, 'Speaker 2');
  });

  test('a saved person is linked again and not asked about', () async {
    final family = FamilyStore.inMemory();
    final mom = await family.add(name: 'Mom', sample: _voice(3, 5), voiceIndex: 2);

    final h1 = await open(family: family);
    await say(h1, 'NEW1', 'Hi');
    h1.controller.pickPerson('S1', mom.id);
    await h1.controller.saveNow();
    harnesses.remove(h1);
    h1.controller.dispose();

    final h2 = await open(family: family);
    final s = h2.controller.speaker('S1');
    expect(s?.personId, mom.id);
    expect(s?.name, 'Mom');
    expect(h2.controller.recognizer.stateOf('S1'), RecognitionState.confirmed);
    expect(h2.controller.recognizer.awaiting, isEmpty);
  });

  test("a deleted person's lines stay", () async {
    final family = FamilyStore.inMemory();
    final mom = await family.add(name: 'Mom', sample: _voice(3, 5), voiceIndex: 2);

    final h1 = await open(family: family);
    await say(h1, 'NEW1', 'Hi');
    h1.controller.pickPerson('S1', mom.id);
    await h1.controller.saveNow();
    harnesses.remove(h1);
    h1.controller.dispose();

    await family.delete(mom.id);
    final h2 = await open(family: family);
    final s = h2.controller.speaker('S1');
    expect(s?.personId, isNull);
    expect(s?.name, 'Mom'); // the saved name is kept
    expect(h2.controller.utterances.single.english, 'Hi');
  });

  test('clear removes the file and a waiting save does not bring it back', () async {
    final h = await open();
    await say(h, 'NEW1', 'One');
    await h.controller.saveNow();
    expect(file.existsSync(), isTrue);
    await say(h, 'NEW1', 'Two'); // its save is waiting when the user clears
    h.controller.clearConversation();
    await store.delete(); // runs after the controller's own delete
    expect(file.existsSync(), isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 1300));
    expect(file.existsSync(), isFalse);
  });

  test('merge, rename, delete-line and remove-speaker are in the saved file', () async {
    final h = await open();
    await say(h, 'NEW1', 'One');
    await say(h, 'NEW2', 'Two', seed: 53);
    await say(h, 'NEW1', 'Three');
    await say(h, 'NEW3', 'Four', seed: 71);
    h.controller.merge('S1', 'S2');
    await h.controller.renameSpeaker('S2', 'Dara', remember: false);
    h.controller.deleteUtterance(h.controller.utterances.first.id); // "One"
    h.controller.removeSpeaker('S3');
    await h.controller.saveNow();

    final saved = await store.read();
    expect(saved, isNotNull);
    expect([for (final l in saved!.lines) l.english], ['Two', 'Three']);
    expect(saved.speakers.map((s) => s.id), ['S2']);
    expect(saved.speakers.single.name, 'Dara');
    expect(saved.nextSpeakerNumber, 4);
  });

  test('my own lines stay mine, also after my voice is forgotten', () async {
    final family = FamilyStore.inMemory();
    await family.setMe(_voice(3, 5));
    final h1 = await open(family: family);
    await say(h1, 'S0', 'Mine');
    await h1.controller.saveNow();
    harnesses.remove(h1);
    h1.controller.dispose();

    final h2 = await open(family: family);
    expect(h2.controller.utterances.single.speakerId, 'S0');
    expect(h2.controller.allSpeakers.where((s) => s.id == 'S0'), hasLength(1));
    harnesses.remove(h2);
    h2.controller.dispose();

    await family.removeMe();
    final h3 = await open(family: family);
    expect(h3.controller.speaker('S0')?.name, 'Me');
    expect(h3.controller.utterances.single.english, 'Mine');
  });

  test('restored lines are redrawn when the voice has loaded', () async {
    final h1 = await open();
    await say(h1, 'NEW1', 'One');
    await h1.controller.saveNow();

    final voice = Completer<void>();
    final h2 = Harness(conversation: store, saved: await store.read());
    harnesses.add(h2);
    h2.narrator
      ..canSpeakEnglish = false
      ..loading = voice.future;
    await h2.controller.init();
    expect(h2.controller.canPlay(h2.controller.utterances.single), isFalse);

    var redraws = 0;
    h2.controller.addListener(() => redraws++);
    h2.narrator.canSpeakEnglish = true;
    voice.complete();
    await pumpEventQueue();
    expect(redraws, greaterThan(0));
    expect(h2.controller.canPlay(h2.controller.utterances.single), isTrue);
  });

  testWidgets('without a store nothing is scheduled', (tester) async {
    final h = Harness();
    harnesses.add(h);
    await h.controller.init();
    await h.controller.start();
    // Not say(): pumpEventQueue never ends under the test's fake clock.
    h.translation.result = [TranslatedSegment(speaker: 'NEW1', khmer: '', english: 'One')];
    h.capture.chunkController.add(AudioChunk(samples: _voice(2, 37), startedAt: DateTime.now()));
    await tester.pump();
    await tester.pump();
    expect(h.controller.utterances, hasLength(1));
    await h.controller.stop();
    // If a save timer had been scheduled, this test would fail with a pending timer.
  });

  test('saveNow writes at once', () async {
    final h = await open();
    await say(h, 'NEW1', 'One');
    await h.controller.saveNow();
    expect(file.existsSync(), isTrue);
    final saved = await store.read();
    expect(saved?.lines.single.english, 'One');
  });
}