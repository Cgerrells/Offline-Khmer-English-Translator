import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/translation_types.dart';
import 'package:khmer_translator/ai/speaker_registry.dart';
import 'package:khmer_translator/app/family_recognizer.dart';
import 'package:khmer_translator/audio/audio_chunk.dart';
import 'package:khmer_translator/storage/family_store.dart';

import 'fakes.dart';

const _rate = 16000;

Int16List _samples(int n) => Int16List.fromList(List.generate(n, (i) => (i * 37) % 2000 - 1000));

class _Rig {
  _Rig() {
    speakers = SpeakerRegistry(clock: () => now);
    recognizer = FamilyRecognizer(family: family, speakers: speakers, clock: () => now);
  }

  DateTime now = DateTime(2030, 1, 1, 9);
  final family = FamilyStore.inMemory();
  late final SpeakerRegistry speakers;
  late final FamilyRecognizer recognizer;
  final service = FakeTranslation(<TranslatedSegment>[]);

  /// One single-speaker chunk of [sampleCount] samples said by [label] ("NEW1" = a new voice).
  String hear(int sampleCount, {String label = 'NEW1'}) {
    final ids = speakers.resolve(
      [TranslatedSegment(speaker: label, khmer: '', english: 'hi')],
      AudioChunk(samples: _samples(sampleCount), startedAt: now),
    );
    recognizer.onResolved();
    return ids.single;
  }

  Future<SavedPerson> save(String name, {double seconds = 3}) async {
    final p = await family.add(name: name, sample: _samples((seconds * _rate).round()), voiceIndex: 6);
    // Distinct lastHeard values keep `people` order deterministic.
    await family.touch(p.id, DateTime(2020, 1, 1).add(Duration(minutes: family.people.length)));
    return p;
  }

  String labelOf(SavedPerson p) => 'P${family.people.indexOf(p) + 1}';

  Future<void> pump() => recognizer.pump(service);

  /// Saves and seeds the user's own voice; returns the Me speaker id.
  Future<String> teachMe() async {
    await family.setMe(_samples(3 * _rate));
    speakers.seedMe(family.me!);
    recognizer.markLinked(speakers.meSpeakerId!);
    return speakers.meSpeakerId!;
  }

  /// A speaker with a pending "Is this Mom?" guess.
  Future<String> guessedMom() async {
    final mom = await save('Mom');
    service.identifyResult = IdentifyResult(labelOf(mom), MatchConfidence.medium);
    final id = hear(2 * _rate);
    await pump();
    expect(recognizer.stateOf(id), RecognitionState.guess);
    return id;
  }
}

void main() {
  test('guess then confirm links and touches', () async {
    final r = _Rig();
    final mom = await r.save('Mom');
    await r.save('Aunt Sophea');
    r.service.identifyResult = IdentifyResult(r.labelOf(mom), MatchConfidence.medium);

    final id = r.hear(2 * _rate);
    expect(r.recognizer.stateOf(id), RecognitionState.unasked);
    await r.pump();

    expect(r.service.identifyCalls.single, ['P1', 'P2']);
    expect(r.recognizer.stateOf(id), RecognitionState.guess);
    expect(r.recognizer.guessOf(id), mom.id);

    r.recognizer.confirm(id);
    await pumpEventQueue();
    expect(r.recognizer.stateOf(id), RecognitionState.confirmed);
    final s = r.speakers.speaker(id)!;
    expect(s.personId, mom.id);
    expect(s.name, 'Mom');
    expect(s.voiceIndex, 6);
    expect(mom.lastHeard, r.now);
    expect(r.recognizer.awaiting, isEmpty);
  });

  test('none result asks who is this', () async {
    final r = _Rig();
    await r.save('Mom');
    r.service.identifyResult = const IdentifyResult(null, MatchConfidence.low);
    final id = r.hear(2 * _rate);
    await r.pump();
    expect(r.recognizer.stateOf(id), RecognitionState.whoIsThis);
    expect(r.recognizer.guessOf(id), isNull);
    expect(r.recognizer.awaiting, [id]);
  });

  test('empty family skips identify', () async {
    final r = _Rig();
    final id = r.hear(2 * _rate);
    expect(r.recognizer.stateOf(id), RecognitionState.whoIsThis);
    await r.pump();
    expect(r.service.identifyCalls, isEmpty);
    expect(r.recognizer.activePrompt, id);
  });

  test('high match to confirmed person merges silently; medium asks', () async {
    final r = _Rig();
    final mom = await r.save('Mom');
    final merges = <(String, String)>[];
    r.recognizer.onSilentMerge = (from, into) {
      merges.add((from, into));
      r.speakers.merge(from, into);
    };

    r.service.identifyResult = const IdentifyResult('P1', MatchConfidence.medium);
    final s1 = r.hear(2 * _rate);
    await r.pump();
    r.recognizer.confirm(s1);

    // Mom comes back as a new voice: high confidence → merged into S1 without asking.
    r.service.identifyResult = const IdentifyResult('P1', MatchConfidence.high);
    final s2 = r.hear(2 * _rate, label: 'NEW2');
    await r.pump();
    expect(r.service.identifyCalls.last, ['P1']); // confirmed-here people are candidates
    expect(merges, [(s2, s1)]);
    expect(r.speakers.speaker(s2)!.id, s1);
    expect(r.recognizer.stateOf(s1), RecognitionState.confirmed);
    expect(r.recognizer.awaiting, isEmpty);

    // Anything less than high asks as usual.
    r.service.identifyResult = const IdentifyResult('P1', MatchConfidence.medium);
    final s3 = r.hear(2 * _rate, label: 'NEW3');
    await r.pump();
    expect(merges, hasLength(1));
    expect(r.recognizer.stateOf(s3), RecognitionState.guess);
    expect(r.recognizer.guessOf(s3), mom.id);

    // Confirming it never links a second live speaker to Mom: it merges into S1.
    r.recognizer.confirm(s3);
    expect(r.speakers.speakerForPerson(mom.id), s1);
    expect(r.speakers.speaker(s3)!.id, s1);
    expect(r.speakers.speakers.where((s) => s.personId == mom.id), hasLength(1));
  });

  test('never links without confirm', () async {
    final r = _Rig();
    await r.save('Mom');
    r.service.identifyResult = const IdentifyResult('P1', MatchConfidence.high);
    final id = r.hear(2 * _rate);
    await r.pump();
    expect(r.recognizer.stateOf(id), RecognitionState.guess);
    expect(r.speakers.speaker(id)!.personId, isNull);
    expect(r.speakers.speaker(id)!.name, 'Speaker 1');
  });

  test('stale identify result is dropped', () async {
    final r = _Rig();
    await r.save('Mom');
    final merges = <(String, String)>[];
    r.recognizer.onSilentMerge = (from, into) {
      merges.add((from, into));
      r.speakers.merge(from, into);
    };

    // Mom is confirmed on S1, so a high match to her would be merged silently if applied.
    r.service.identifyResult = const IdentifyResult('P1', MatchConfidence.medium);
    final confirmed = r.hear(2 * _rate);
    await r.pump();
    r.recognizer.confirm(confirmed);
    r.service.identifyResult = const IdentifyResult('P1', MatchConfidence.high);

    // Merged while identifying: the answer must not be applied to anyone.
    r.service.identifyGate = Completer<void>();
    final s2 = r.hear(2 * _rate, label: 'NEW2');
    final s3 = r.hear(2 * _rate, label: 'NEW3');
    final pending = r.pump();
    await pumpEventQueue();
    expect(r.recognizer.stateOf(s2), RecognitionState.identifying);
    r.speakers.merge(s2, s3);
    r.service.identifyGate!.complete();
    await pending;
    expect(merges, isEmpty);
    expect(r.recognizer.stateOf(s3), RecognitionState.unasked);
    expect(r.recognizer.awaiting, isEmpty);

    // Conversation cleared while identifying; ids are reused afterwards.
    r.service.identifyGate = Completer<void>();
    final pending2 = r.pump(); // S3
    await pumpEventQueue();
    expect(r.recognizer.stateOf(s3), RecognitionState.identifying);
    r.recognizer.reset();
    r.speakers.reset();
    final reused = [r.hear(2 * _rate), r.hear(2 * _rate, label: 'NEW2'), r.hear(2 * _rate, label: 'NEW3')];
    expect(reused.last, s3);
    r.service.identifyGate!.complete();
    await pending2;
    expect(r.recognizer.stateOf(reused.last), RecognitionState.unasked);
    expect(r.recognizer.guessOf(reused.last), isNull);
    expect(r.recognizer.awaiting, isEmpty);
    expect(merges, isEmpty);

    // Not stuck: the next voice is identified.
    r.service.identifyGate = null;
    r.service.identifyResult = const IdentifyResult('P1', MatchConfidence.medium);
    await r.pump();
    expect(r.service.identifyCalls, hasLength(4));
    expect(r.recognizer.stateOf(reused.first), RecognitionState.guess);
  });

  test('short sample waits, then retries once', () async {
    final r = _Rig();
    await r.save('Mom');
    r.service.identifyResult = const IdentifyResult(null, MatchConfidence.low);

    final id = r.hear(_rate ~/ 4); // 0.25 s: too short
    await r.pump();
    expect(r.service.identifyCalls, isEmpty);
    expect(r.recognizer.stateOf(id), RecognitionState.unasked);

    r.hear(2 * _rate, label: id); // reference grows to 2 s
    await r.pump();
    expect(r.service.identifyCalls, hasLength(1));
    expect(r.recognizer.stateOf(id), RecognitionState.whoIsThis);

    r.hear(3 * _rate, label: id); // 3 s: only 1 s longer than last attempt
    await r.pump();
    expect(r.service.identifyCalls, hasLength(1));

    r.hear(5 * _rate, label: id); // 5 s: ≥ 1.5 s longer → one retry
    await r.pump();
    expect(r.service.identifyCalls, hasLength(2));
    expect(r.recognizer.stateOf(id), RecognitionState.whoIsThis);

    r.hear(6 * _rate + 8000, label: id); // grows again, but no third try
    await r.pump();
    expect(r.service.identifyCalls, hasLength(2));
  });

  test('one active prompt, oldest first', () async {
    final r = _Rig();
    final mom = await r.save('Mom');
    final aunt = await r.save('Aunt Sophea');
    final s1 = r.hear(2 * _rate);
    final s2 = r.hear(2 * _rate, label: 'NEW2');
    final s3 = r.hear(2 * _rate, label: 'NEW3');

    r.service.identifyResult = IdentifyResult(r.labelOf(mom), MatchConfidence.medium);
    await r.pump();
    r.service.identifyResult = IdentifyResult(r.labelOf(aunt), MatchConfidence.medium);
    await r.pump();
    r.service.identifyResult = const IdentifyResult(null, MatchConfidence.low);
    await r.pump();

    expect(r.recognizer.awaiting, [s1, s2, s3]);
    expect(r.recognizer.activePrompt, s1);
    r.recognizer.confirm(s1);
    expect(r.recognizer.awaiting, [s2, s3]);
    expect(r.recognizer.activePrompt, s2);
    r.recognizer.pick(s2, aunt.id);
    expect(r.speakers.speaker(s2)!.name, 'Aunt Sophea');
    expect(r.recognizer.activePrompt, s3);
  });

  test('reject, dismiss and undo transitions', () async {
    final r = _Rig();
    final mom = await r.save('Mom');
    r.service.identifyResult = const IdentifyResult('P1', MatchConfidence.medium);
    final a = r.hear(2 * _rate);
    final b = r.hear(2 * _rate, label: 'NEW2');
    await r.pump();
    await r.pump();

    r.recognizer.reject(a);
    expect(r.recognizer.stateOf(a), RecognitionState.whoIsThis);
    expect(r.recognizer.guessOf(a), isNull);
    r.recognizer.dismiss(a);
    expect(r.recognizer.stateOf(a), RecognitionState.dismissed);
    expect(r.recognizer.awaiting, [b]);

    final original = r.speakers.speaker(b)!.voiceIndex;
    r.recognizer.confirm(b);
    expect(r.speakers.speaker(b)!.personId, mom.id);
    r.recognizer.undo(b);
    final s = r.speakers.speaker(b)!;
    expect(r.recognizer.stateOf(b), RecognitionState.whoIsThis);
    expect(s.personId, isNull);
    expect(s.name, 'Speaker 2');
    expect(s.voiceIndex, original);
  });

  test('remember as saves a new person and links', () async {
    final r = _Rig();
    final id = r.hear(2 * _rate);
    await r.recognizer.rememberAs(id, 'Grandpa');
    final p = r.family.people.single;
    expect(p.name, 'Grandpa');
    expect(p.sample.length, 2 * _rate);
    expect(r.speakers.speaker(id)!.personId, p.id);
    expect(r.recognizer.stateOf(id), RecognitionState.confirmed);
  });

  test('remember as with under 0.5 s of audio saves nobody', () async {
    final r = _Rig();
    final id = r.hear(2 * _rate);
    r.speakers.speaker(id)!.referenceSamples = Int16List(_rate ~/ 4);
    await r.recognizer.rememberAs(id, 'Grandpa');
    expect(r.family.people, isEmpty);
    expect(r.speakers.speaker(id)!.personId, isNull);
  });

  test('write-back only for confirmed and only if 0.75 s longer than saved', () async {
    final r = _Rig();
    final mom = await r.save('Mom', seconds: 2);
    r.service.identifyResult = const IdentifyResult('P1', MatchConfidence.medium);
    final id = r.hear(2 * _rate);
    await r.pump();

    r.hear(4 * _rate, label: id); // longer clip, but only a guess
    await pumpEventQueue();
    expect(mom.sample.length, 2 * _rate);

    r.recognizer.confirm(id);
    r.hear(5 * _rate, label: id); // confirmed and ≥ 0.75 s longer than saved
    await pumpEventQueue();
    expect(mom.sample.length, 5 * _rate);
    expect(identical(mom.sample, r.speakers.speaker(id)!.referenceSamples), isFalse);

    await r.family.updateSample(mom.id, _samples(6 * _rate + 4000));
    r.hear(6 * _rate, label: id); // longer than the reference, not than the saved sample
    await pumpEventQueue();
    expect(mom.sample.length, 6 * _rate + 4000);
  });

  test('deleting the guessed person turns the guess into who is this', () async {
    // Explicitly, through forgetPerson.
    final r = _Rig();
    final id = await r.guessedMom();
    final momId = r.recognizer.guessOf(id)!;
    r.recognizer.forgetPerson(momId);
    await r.family.delete(momId);
    expect(r.recognizer.stateOf(id), RecognitionState.whoIsThis);
    expect(r.recognizer.guessOf(id), isNull);
    expect(r.recognizer.activePrompt, id);

    // Guard: the person vanished without forgetPerson; the guess still reads as who is this.
    final r2 = _Rig();
    final id2 = await r2.guessedMom();
    await r2.family.delete(r2.recognizer.guessOf(id2)!);
    expect(r2.recognizer.stateOf(id2), RecognitionState.whoIsThis);
    expect(r2.recognizer.guessOf(id2), isNull);
    expect(r2.recognizer.awaiting, [id2]);
    expect(r2.recognizer.activePrompt, id2);
  });

  test('candidates under 0.5 s are not sent; none left asks who is this directly', () async {
    final r = _Rig();
    final shortMom = await r.save('Mom', seconds: 0.25);
    await r.save('Aunt Sophea');
    r.service.identifyResult = const IdentifyResult(null, MatchConfidence.low);
    r.hear(2 * _rate);
    await r.pump();
    expect(r.service.identifyCalls.single, isNot(contains(r.labelOf(shortMom))));
    expect(r.service.identifyCalls.single, hasLength(1));

    final r2 = _Rig();
    await r2.save('Mom', seconds: 0.25);
    final id = r2.hear(2 * _rate);
    await r2.pump();
    expect(r2.service.identifyCalls, isEmpty);
    expect(r2.recognizer.stateOf(id), RecognitionState.whoIsThis);
    expect(r2.recognizer.activePrompt, id);
  });

  test('undo after a confirm that merged into a confirmed speaker does nothing', () async {
    final r = _Rig();
    final mom = await r.save('Mom');
    r.service.identifyResult = const IdentifyResult('P1', MatchConfidence.medium);
    final s1 = r.hear(2 * _rate);
    await r.pump();
    r.recognizer.confirm(s1);
    final s2 = r.hear(2 * _rate, label: 'NEW2');
    await r.pump();
    expect(r.recognizer.stateOf(s2), RecognitionState.guess);
    r.recognizer.confirm(s2); // merges S2 into S1
    expect(r.speakers.speaker(s2)!.id, s1);

    r.recognizer.undo(s2);
    expect(r.speakers.speaker(s1)!.personId, mom.id);
    expect(r.recognizer.stateOf(s1), RecognitionState.confirmed);
  });

  group('spoken answers', () {
    test('a name-field window closes whatever speaker it was opened for', () async {
      final r = _Rig();
      final a = r.hear(2 * _rate);
      final b = r.hear(2 * _rate);
      r.recognizer.listenForAnswer(a, forNameField: a);
      r.speakers.merge(a, b); // merged in the sheet, then the sheet closes
      r.recognizer.cancelAnswerWindow(speakerId: 'S99', nameFieldOnly: true);
      expect(r.recognizer.answerMode, AnswerMode.none);
      expect(r.recognizer.consumeAnswer(b, 'Grandma'), isFalse);
    });

    test('chatter and non-names in a who-is-this window save nobody', () async {
      final r = _Rig();
      final me = await r.teachMe();
      final said = <String>[];
      r.recognizer.onSpeak = said.add;
      final id = r.hear(2 * _rate);
      expect(r.recognizer.stateOf(id), RecognitionState.whoIsThis);

      r.recognizer.askedAloud(id);
      expect(r.recognizer.consumeAnswer(me, "I don't know"), isTrue);
      expect(said, ["Sorry, I didn't catch that"]);

      r.recognizer.listenForAnswer(id);
      final relative = r.hear(2 * _rate);
      expect(r.recognizer.consumeAnswer(relative, 'Come and eat, the rice is getting cold'), isTrue);
      await pumpEventQueue();
      expect(r.family.people, isEmpty);
      expect(r.recognizer.stateOf(id), RecognitionState.whoIsThis);
      expect(r.speakers.speaker(id)!.name, 'Speaker 1');

      r.recognizer.askedAloud(id);
      expect(r.recognizer.consumeAnswer(me, "Yes, it's Grandma"), isTrue);
      await pumpEventQueue();
      expect(r.family.people.single.name, 'Grandma');
    });

    test('cancelAnswerWindow closes only the matching window', () async {
      final r = _Rig();
      final id = await r.guessedMom();
      r.recognizer.listenForAnswer(id);
      r.recognizer.cancelAnswerWindow(speakerId: id, nameFieldOnly: true); // a prompt window: kept
      expect(r.recognizer.answerMode, AnswerMode.anyVoice);
      r.recognizer.cancelAnswerWindow(speakerId: 'S99'); // another speaker: kept
      expect(r.recognizer.answerMode, AnswerMode.anyVoice);

      r.recognizer.listenForAnswer(id, forNameField: id);
      r.recognizer.cancelAnswerWindow(speakerId: id, nameFieldOnly: true);
      expect(r.recognizer.answerMode, AnswerMode.none);
      expect(r.recognizer.consumeAnswer(id, 'Grandma'), isFalse);
      expect(r.recognizer.nameFieldAnswer.value, isNull);
    });

    test('me-only window ignores other voices', () async {
      final r = _Rig();
      final me = await r.teachMe();
      final id = await r.guessedMom();
      r.recognizer.askedAloud(id);
      expect(r.recognizer.answerMode, AnswerMode.meOnly);
      expect(r.recognizer.answerSpeakerId, id);

      final other = r.hear(2 * _rate);
      expect(r.recognizer.consumeAnswer(other, 'Yes'), isFalse);
      expect(r.recognizer.consumeAnswer(id, 'Yes'), isFalse);
      expect(r.recognizer.stateOf(id), RecognitionState.guess);
      expect(r.recognizer.answerMode, AnswerMode.meOnly);

      expect(r.recognizer.consumeAnswer(me, 'Yes'), isTrue);
      expect(r.recognizer.stateOf(id), RecognitionState.confirmed);
    });

    test('yes from me confirms and hides the line', () async {
      final r = _Rig();
      final me = await r.teachMe();
      final said = <String>[];
      r.recognizer.onSpeak = said.add;
      final id = await r.guessedMom();
      r.recognizer.askedAloud(id);
      expect(r.recognizer.hasAskedAloud(id), isTrue);

      expect(r.recognizer.consumeAnswer(me, "Yes, that's right."), isTrue);
      expect(r.recognizer.stateOf(id), RecognitionState.confirmed);
      expect(r.speakers.speaker(id)!.name, 'Mom');
      expect(said, ['Okay, Mom']);
      expect(r.recognizer.answerMode, AnswerMode.none);
      // The window is closed: Me's next line is ordinary conversation.
      expect(r.recognizer.consumeAnswer(me, 'Yes'), isFalse);
    });

    test('no then name creates a person', () async {
      final r = _Rig();
      final me = await r.teachMe();
      final said = <String>[];
      r.recognizer.onSpeak = said.add;
      final id = await r.guessedMom();
      r.recognizer.askedAloud(id);

      expect(r.recognizer.consumeAnswer(me, 'No'), isTrue);
      expect(r.recognizer.stateOf(id), RecognitionState.whoIsThis);
      expect(said, ['Who is this?']);
      // Asked again aloud: a new window for the name.
      expect(r.recognizer.answerMode, AnswerMode.meOnly);
      expect(r.recognizer.hasAskedAloud(id), isTrue);

      expect(r.recognizer.consumeAnswer(me, "That's Uncle Dara."), isTrue);
      await pumpEventQueue();
      final dara = r.family.people.firstWhere((p) => p.name == 'Uncle Dara');
      expect(r.family.people.length, 2);
      expect(r.speakers.speaker(id)!.personId, dara.id);
      expect(r.recognizer.stateOf(id), RecognitionState.confirmed);
      expect(said, ['Who is this?', 'Saved Uncle Dara']);
      expect(r.family.people.any((p) => p.id == FamilyStore.meId), isFalse);
    });

    test('spoken name matches existing person', () async {
      final r = _Rig();
      final me = await r.teachMe();
      final said = <String>[];
      r.recognizer.onSpeak = said.add;
      final sophea = await r.save('Aunt Sophea');
      r.service.identifyResult = const IdentifyResult(null, MatchConfidence.low);
      final id = r.hear(2 * _rate);
      await r.pump();
      expect(r.recognizer.stateOf(id), RecognitionState.whoIsThis);
      r.recognizer.askedAloud(id);

      // "Yes" is not a name.
      expect(r.recognizer.consumeAnswer(me, 'Yes'), isTrue);
      expect(r.recognizer.stateOf(id), RecognitionState.whoIsThis);
      expect(said, ["Sorry, I didn't catch that"]);
      expect(r.recognizer.answerMode, AnswerMode.none);

      r.recognizer.askedAloud(id);
      expect(r.recognizer.consumeAnswer(me, 'It is Sophea'), isTrue);
      await pumpEventQueue();
      expect(r.speakers.speaker(id)!.personId, sophea.id);
      expect(r.family.people.length, 1);
      expect(said.last, 'Okay, Aunt Sophea');
    });

    test('not understood keeps the prompt and says sorry once', () async {
      final r = _Rig();
      final me = await r.teachMe();
      final said = <String>[];
      r.recognizer.onSpeak = said.add;
      final id = await r.guessedMom();
      r.recognizer.askedAloud(id);
      expect(r.recognizer.consumeAnswer(me, 'maybe later'), isTrue);
      expect(r.recognizer.stateOf(id), RecognitionState.guess);
      expect(r.recognizer.activePrompt, id);
      expect(said, ["Sorry, I didn't catch that"]);
      expect(r.recognizer.consumeAnswer(me, 'maybe later'), isFalse);
      expect(said.length, 1);
    });

    test('window expires after 10 s', () async {
      final r = _Rig();
      final me = await r.teachMe();
      final said = <String>[];
      r.recognizer.onSpeak = said.add;
      final id = await r.guessedMom();
      r.recognizer.askedAloud(id);
      r.now = r.now.add(const Duration(seconds: 10, milliseconds: 1));
      expect(r.recognizer.answerMode, AnswerMode.none);
      expect(r.recognizer.consumeAnswer(me, 'Yes'), isFalse);
      expect(r.recognizer.stateOf(id), RecognitionState.guess);
      expect(said, isEmpty);
      // Not asked aloud again for this speaker.
      expect(r.recognizer.hasAskedAloud(id), isTrue);

      r.recognizer.askedAloud(id);
      r.now = r.now.add(const Duration(seconds: 9));
      expect(r.recognizer.consumeAnswer(me, 'Yes'), isTrue);
    });

    test('any-voice window accepts first utterance within 8 s', () async {
      final r = _Rig();
      final said = <String>[];
      r.recognizer.onSpeak = said.add;
      final id = await r.guessedMom();
      r.recognizer.listenForAnswer(id);
      expect(r.recognizer.answerMode, AnswerMode.anyVoice);
      r.now = r.now.add(const Duration(seconds: 7));
      final anyone = r.hear(2 * _rate);
      expect(r.recognizer.consumeAnswer(anyone, 'yeah'), isTrue);
      expect(r.recognizer.stateOf(id), RecognitionState.confirmed);
      expect(said, isEmpty); // tap-and-speak answers are not confirmed aloud

      final other = r.hear(2 * _rate, label: 'NEW1');
      await r.pump();
      r.recognizer.listenForAnswer(other);
      r.now = r.now.add(const Duration(seconds: 8, milliseconds: 1));
      expect(r.recognizer.consumeAnswer(anyone, 'yes'), isFalse);
      expect(r.recognizer.answerMode, AnswerMode.none);
    });

    test('name field answer fills field without linking', () async {
      final r = _Rig();
      final id = r.hear(2 * _rate);
      expect(r.recognizer.stateOf(id), RecognitionState.whoIsThis);
      r.recognizer.listenForAnswer(id, forNameField: id);
      expect(r.recognizer.consumeAnswer(id, "It's my grandma."), isTrue);
      expect(r.recognizer.nameFieldAnswer.value, 'Grandma');
      await pumpEventQueue();
      expect(r.family.people, isEmpty);
      expect(r.speakers.speaker(id)!.personId, isNull);
      expect(r.recognizer.stateOf(id), RecognitionState.whoIsThis);
      expect(r.recognizer.answerMode, AnswerMode.none);
      r.recognizer.clearNameFieldAnswer();
      expect(r.recognizer.nameFieldAnswer.value, isNull);
    });

    test('a prompt answered by tap closes its window', () async {
      final r = _Rig();
      final me = await r.teachMe();
      final id = await r.guessedMom();
      r.recognizer.askedAloud(id);
      r.recognizer.dismiss(id);
      expect(r.recognizer.answerMode, AnswerMode.none);
      expect(r.recognizer.consumeAnswer(me, 'Yes'), isFalse);
    });

    test('expired window is kept for late translations until dropped', () async {
      final r = _Rig();
      final me = await r.teachMe();
      final id = await r.guessedMom();
      final opened = r.now;
      r.recognizer.askedAloud(id);
      r.now = r.now.add(const Duration(seconds: 12));
      r.recognizer.dropExpiredAnswerWindow();
      expect(
        r.recognizer.consumeAnswer(me, 'Yes', spokenAt: opened.add(const Duration(seconds: 9))),
        isFalse,
      );

      r.recognizer.askedAloud(id);
      final second = r.now;
      r.now = r.now.add(const Duration(seconds: 12));
      expect(r.recognizer.answerMode, AnswerMode.none);
      expect(
        r.recognizer.consumeAnswer(me, 'Yes', spokenAt: second.add(const Duration(seconds: 9))),
        isTrue,
      );
      expect(r.recognizer.stateOf(id), RecognitionState.confirmed);
    });

    test('reset closes the window', () async {
      final r = _Rig();
      final me = await r.teachMe();
      final id = await r.guessedMom();
      r.recognizer.askedAloud(id);
      r.recognizer.reset();
      expect(r.recognizer.answerMode, AnswerMode.none);
      expect(r.recognizer.consumeAnswer(me, 'Yes'), isFalse);
    });
  });
}
