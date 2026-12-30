import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/translation_types.dart';
import 'package:khmer_translator/audio/audio_chunk.dart';
import 'package:khmer_translator/storage/family_store.dart';

import 'fakes.dart';

Int16List _voice(double seconds, int seed) =>
    Int16List.fromList(List.generate((seconds * 16000).round(), (i) => (i * seed) % 2000 - 1000));

void main() {
  Future<Harness> start({FamilyStore? family}) async {
    final h = Harness(family: family ?? FamilyStore.inMemory());
    await h.controller.init();
    await h.controller.start();
    return h;
  }

  Future<void> say(Harness h, String speaker, String english, {int seed = 37}) async {
    h.translation.result = [TranslatedSegment(speaker: speaker, khmer: '', english: english)];
    h.capture.chunkController.add(AudioChunk(samples: _voice(2, seed), startedAt: DateTime.now()));
    await pumpEventQueue();
  }

  List<String> lines(Harness h) => [for (final u in h.controller.utterances) u.english];

  test('a deleted line comes back in its place', () async {
    final h = await start();
    final c = h.controller;
    await say(h, 'NEW1', 'One');
    await say(h, 'NEW2', 'Two', seed: 53);
    await say(h, 'NEW1', 'Three');
    final removed = c.deleteUtterance(c.utterances[1].id)!;
    expect(lines(h), ['One', 'Three']);
    await say(h, 'NEW1', 'Four');
    c.restoreUtterance(removed);
    c.restoreUtterance(removed); // tapping twice adds it once
    expect(lines(h), ['One', 'Two', 'Three', 'Four']);
    expect(c.deleteUtterance(999), isNull);
    await c.stop();
  });

  test('a nameless speaker without lines is no longer asked about', () async {
    final h = await start();
    final c = h.controller;
    await say(h, 'NEW1', 'One');
    expect(c.recognizer.awaiting, ['S1']);
    c.deleteUtterance(c.utterances.single.id);
    expect(c.recognizer.awaiting, isEmpty);
    await c.stop();
  });

  test('removing a speaker takes their lines, and the voice can come back as someone new', () async {
    final h = await start();
    final c = h.controller;
    await say(h, 'NEW1', 'One');
    await say(h, 'NEW2', 'Two', seed: 53);
    await say(h, 'NEW1', 'Three');
    c.removeSpeaker('S1');
    expect(lines(h), ['Two']);
    expect(c.speaker('S1'), isNull);
    expect(c.recognizer.awaiting, isNot(contains('S1')));
    await say(h, 'NEW1', 'Four');
    expect(c.utterances.last.speakerId, 'S3');
    expect(c.speaker('S3'), isNotNull);
    await c.stop();
  });

  test('removing a speaker others were merged into forgets those too', () async {
    final h = await start();
    final c = h.controller;
    await say(h, 'NEW1', 'One');
    await say(h, 'NEW2', 'Two', seed: 53);
    c.merge('S1', 'S2');
    c.removeSpeaker('S2');
    expect(lines(h), isEmpty);
    expect(c.speaker('S1'), isNull);
    await say(h, 'NEW1', 'Again');
    expect(c.speaker(c.utterances.single.speakerId), isNotNull);
    await c.stop();
  });

  test('removing unnamed speakers keeps the user, named and saved people', () async {
    final family = FamilyStore.inMemory();
    await family.setMe(_voice(3, 11));
    await family.add(name: 'Mom', sample: _voice(3, 5), voiceIndex: 2);
    final h = await start(family: family);
    final c = h.controller;
    await say(h, 'NEW1', 'Named');
    await c.renameSpeaker('S1', 'Grandpa', remember: false);
    await say(h, 'NEW2', 'Saved', seed: 53);
    c.pickPerson('S2', family.people.single.id);
    await say(h, 'NEW3', 'Nobody', seed: 71);
    await say(h, 'S0', 'Mine', seed: 11);
    expect([for (final s in c.unnamedSpeakers) s.id], ['S3']);
    expect(c.lineCount('S3'), 1);
    c.removeUnnamedSpeakers();
    expect(lines(h), ['Named', 'Saved', 'Mine']);
    c.removeSpeaker('S0'); // never the user
    expect(c.speakers.meSpeakerId, 'S0');
    c.removeSpeaker('S2');
    expect(family.people.single.name, 'Mom');
    await c.stop();
  });
}
