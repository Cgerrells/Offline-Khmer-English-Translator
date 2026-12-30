import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/translation_types.dart';
import 'package:khmer_translator/app/family_recognizer.dart';
import 'package:khmer_translator/audio/audio_chunk.dart';
import 'package:khmer_translator/storage/family_store.dart';

import 'fakes.dart';

const _rate = 16000;

/// [seconds] of audio whose values depend on [seed], so different voices are told apart.
Int16List _voice(double seconds, int seed) =>
    Int16List.fromList(List.generate((seconds * _rate).round(), (i) => (i * seed) % 2000 - 1000));

AudioChunk _chunk({double seconds = 2, int seed = 37}) =>
    AudioChunk(samples: _voice(seconds, seed), startedAt: DateTime.now()); // real clock

void main() {
  Future<Harness> start({FamilyStore? family, bool withMe = false}) async {
    final f = family ?? FamilyStore.inMemory();
    if (withMe) await f.setMe(_voice(3, 11));
    final h = Harness(family: f);
    h.controller.settings.speakOnSpeaker = true;
    await h.controller.init();
    await h.controller.start();
    return h;
  }

  Future<void> say(Harness h, String speaker, String english, {double seconds = 2, int seed = 37}) async {
    h.translation.result = [TranslatedSegment(speaker: speaker, khmer: '', english: english)];
    h.capture.chunkController.add(_chunk(seconds: seconds, seed: seed));
    await pumpEventQueue();
  }

  group('naming a visitor without remembering them', () {
    test('ends the prompt, drops a late identify result and narrates the new name', () async {
      final family = FamilyStore.inMemory();
      await family.add(name: 'Mom', sample: _voice(3, 5), voiceIndex: 2);
      final h = await start(family: family);
      final c = h.controller;
      h.translation.identifyGate = Completer<void>();
      await say(h, 'NEW1', 'Hello');
      expect(c.recognizer.stateOf('S1'), RecognitionState.identifying);

      await c.renameSpeaker('S1', 'Grandpa', remember: false);
      expect(c.speaker('S1')!.name, 'Grandpa');
      expect(c.recognizer.activePrompt, isNull);

      // The identify answer for S1 arrives after the hand-given name: dropped.
      h.translation.identifyResult = const IdentifyResult('P1', MatchConfidence.medium);
      final gate = h.translation.identifyGate!;
      h.translation.identifyGate = null;
      gate.complete();
      await pumpEventQueue();
      expect(c.recognizer.stateOf('S1'), isNot(RecognitionState.guess));
      expect(c.recognizer.guessOf('S1'), isNull);
      expect(c.recognizer.awaiting, isNot(contains('S1')));

      // Narration uses the hand-given name, not "Speaker 1".
      await say(h, 'NEW2', 'Hi', seed: 53); // someone else in between
      await say(h, 'S1', 'Again');
      expect(h.narrator.spoken.last, 'Grandpa: Again');
      await c.stop();
    });

    test('a who-is-this prompt goes away and the next voice can be asked about', () async {
      final h = await start();
      final c = h.controller;
      await say(h, 'NEW1', 'Hello');
      expect(c.recognizer.activePrompt, 'S1');

      await c.renameSpeaker('S1', 'Neighbour', remember: false);
      expect(c.recognizer.activePrompt, isNull);

      await say(h, 'NEW2', 'Hi', seed: 53);
      expect(c.recognizer.activePrompt, 'S2');
      await c.stop();
    });
  });

  group('failed clips', () {
    test('a segment with empty english shows a placeholder card and is not narrated', () async {
      final h = await start();
      final c = h.controller;

      // Khmer heard but not translated.
      h.translation.result = [TranslatedSegment(speaker: 'NEW1', khmer: 'khmer text', english: '')];
      h.capture.chunkController.add(_chunk(seconds: 2));
      await pumpEventQueue();
      expect(c.utterances.single.english, '(Could not translate)');
      expect(c.utterances.single.khmer, 'khmer text');
      expect(c.utterances.single.speakerId, 'S1');
      expect(h.narrator.spoken, isEmpty);

      // Nothing understood at all.
      h.translation.result = [TranslatedSegment(speaker: 'NEW2', khmer: '', english: '')];
      h.capture.chunkController.add(_chunk(seconds: 2, seed: 53));
      await pumpEventQueue();
      expect(c.utterances.length, 2);
      expect(c.utterances.last.english, '(Unclear)');
      expect(c.utterances.last.speakerId, 'S2');
      expect(h.narrator.spoken, isEmpty);

      // A segment with nothing returned at all is dropped.
      h.translation.result = [TranslatedSegment(speaker: '', khmer: '', english: '')];
      h.capture.chunkController.add(_chunk(seconds: 2, seed: 71));
      await pumpEventQueue();
      expect(c.utterances.length, 2);
      await c.stop();
    });
  });

  group('deleting a person with a pending guess', () {
    Future<(Harness, SavedPerson)> guessed() async {
      final family = FamilyStore.inMemory();
      final mom = await family.add(name: 'Mom', sample: _voice(3, 5), voiceIndex: 2);
      final h = await start(family: family, withMe: true);
      h.translation.identifyResult = const IdentifyResult('P1', MatchConfidence.medium);
      await say(h, 'NEW1', 'Hello');
      expect(h.controller.recognizer.stateOf('S1'), RecognitionState.guess);
      expect(h.narrator.spoken, contains('Is this Mom?'));
      return (h, mom);
    }

    test('delete: the prompt becomes who is this and is asked aloud', () async {
      final (h, mom) = await guessed();
      final c = h.controller;
      await c.deletePerson(mom.id);
      await pumpEventQueue();
      expect(c.recognizer.stateOf('S1'), RecognitionState.whoIsThis);
      expect(c.recognizer.activePrompt, 'S1');
      expect(h.narrator.spoken.last, 'Who is this?');
      await c.stop();
    });

    test('forget all: the prompt becomes who is this', () async {
      final (h, _) = await guessed();
      final c = h.controller;
      await c.forgetAllPeople();
      await pumpEventQueue();
      expect(c.recognizer.stateOf('S1'), RecognitionState.whoIsThis);
      expect(c.recognizer.activePrompt, 'S1');
      expect(h.narrator.spoken.last, 'Who is this?');
      await c.stop();
    });
  });

  test("a tap-to-speak answer labelled as the prompt speaker doesn't become their voice", () async {
    final h = await start();
    final c = h.controller;
    await say(h, 'NEW1', 'Hello', seconds: 2, seed: 37); // the relative
    final relativeVoice = Int16List.fromList(c.speaker('S1')!.referenceSamples);
    expect(c.recognizer.stateOf('S1'), RecognitionState.whoIsThis);

    // No Me voice: the user answers, and the on-device service labels that (longer) clip as S1.
    c.listenForAnswer('S1');
    await say(h, 'S1', "It's my grandma Sophea", seconds: 4, seed: 91);
    await pumpEventQueue();
    expect(c.utterances, hasLength(1));

    final saved = c.family.people.single;
    expect(saved.name, 'Grandma Sophea');
    expect(saved.sample, relativeVoice);
    expect(c.speaker('S1')!.referenceSamples, relativeVoice);
    await c.stop();
  });

  test("Me's own lines are shown but not read aloud", () async {
    final h = await start(withMe: true);
    final c = h.controller;
    await say(h, 'S0', 'How are you?', seed: 11);
    expect(c.utterances.single.english, 'How are you?');
    expect(h.narrator.spoken.where((s) => s.contains('How are you?')), isEmpty);

    await say(h, 'NEW1', 'Fine, thanks');
    expect(h.narrator.spoken.where((s) => s.contains('Fine, thanks')), hasLength(1));
    await c.stop();
  });
}

