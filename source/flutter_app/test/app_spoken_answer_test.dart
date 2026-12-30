import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/translation_types.dart';
import 'package:khmer_translator/app/family_recognizer.dart';
import 'package:khmer_translator/app/spoken_answer.dart';
import 'package:khmer_translator/audio/audio_chunk.dart';
import 'package:khmer_translator/storage/family_store.dart';

import 'fakes.dart';

SavedPerson _person(String id, String name) =>
    SavedPerson(id: id, name: name, voiceIndex: 0, lastHeard: DateTime(2030), sample: Int16List(0));

AudioChunk _chunk() => AudioChunk(
      samples: Int16List.fromList(List.generate(16000 * 2, (i) => (i * 37) % 2000 - 1000)),
      startedAt: DateTime.now(), // these tests run on the real clock
    );

void main() {
  group('parseYesNo', () {
    test('yes', () {
      for (final s in ['Yes.', 'yeah', "that's right", 'Yep!', 'Correct', 'It is', 'That’s right']) {
        expect(parseYesNo(s), isA<SaidYes>(), reason: s);
      }
    });

    test('no', () {
      for (final s in ['No', "it's not", 'nope', 'Wrong.', "No, it isn't", "That's not right", 'It’s not']) {
        expect(parseYesNo(s), isA<SaidNo>(), reason: s);
      }
    });

    test('anything else is not understood', () {
      for (final s in ['maybe later', '', '   ', 'I know her']) {
        expect(parseYesNo(s), isNull, reason: s);
      }
    });
  });

  group('parseName', () {
    test('strips a leading phrase and title-cases', () {
      expect(parseName("That's Uncle Dara"), 'Uncle Dara');
      expect(parseName('it is mom.'), 'Mom');
      expect(parseName('my grandma'), 'Grandma');
      expect(parseName("That's my cousin vanna!"), 'Cousin Vanna');
      expect(parseName('This is   SOPHEA'), 'Sophea');
      expect(parseName('Dara'), 'Dara');
    });

    test('leading yes / filler is stripped before the prefix', () {
      expect(parseName("Yes, it's Grandma"), 'Grandma');
      expect(parseName("Oh, that's my aunt Sophea"), 'Aunt Sophea');
      expect(parseName('Um, so this is Dara'), 'Dara');
      expect(parseName('Yeah. My uncle'), 'Uncle');
    });

    test('non-names and long sentences are rejected', () {
      for (final s in [
        "I don't know",
        'I do not know',
        'Dunno',
        'No idea',
        "I'm not sure",
        'Skip',
        'Never mind',
        "It's me",
        'Myself',
        'Come and eat, the rice is getting cold',
        'Grandma is here with all the kids',
      ]) {
        expect(parseName(s), isNull, reason: s);
      }
      expect(parseName('Great Aunt Sophea Chan'), 'Great Aunt Sophea Chan'); // 4 words is fine
    });

    test('empty is null', () {
      expect(parseName(''), isNull);
      expect(parseName('  .  '), isNull);
      expect(parseName("it's"), isNull);
    });
  });

  group('matchPerson', () {
    final people = [_person('p1', 'Mom'), _person('p2', 'Aunt Sophea'), _person('p3', 'Grandpa')];

    test('exact, case-insensitive', () {
      expect(matchPerson('mom', people)?.id, 'p1');
      expect(matchPerson('Aunt Sophea', people)?.id, 'p2');
      expect(matchPerson('GRANDPA', people)?.id, 'p3');
    });

    test('ignoring a leading relation word', () {
      expect(matchPerson('Sophea', people)?.id, 'p2');
      expect(matchPerson('Uncle Sophea', people)?.id, 'p2');
    });

    test('no match', () {
      expect(matchPerson('Dara', people), isNull);
      expect(matchPerson('', people), isNull);
      expect(matchPerson('Aunt', people), isNull);
    });
  });

  group('controller', () {
    Future<Harness> start({bool withMe = true}) async {
      final family = FamilyStore.inMemory();
      if (withMe) await family.setMe(Int16List(3 * 16000));
      final h = Harness(
        family: family,
        translation: [TranslatedSegment(speaker: 'NEW1', khmer: 'សួស្តី', english: 'Hello')],
      );
      h.controller.settings.speakOnSpeaker = true;
      await h.controller.init();
      await h.controller.start();
      return h;
    }

    Future<void> say(Harness h, String speaker, String english) async {
      h.translation.result = [TranslatedSegment(speaker: speaker, khmer: '', english: english)];
      h.capture.chunkController.add(_chunk());
      await pumpEventQueue();
    }

    test('Me is a linked speaker from the start and again after clearing', () async {
      final h = await start();
      final c = h.controller;
      expect(c.speakers.meSpeakerId, 'S0');
      expect(c.speaker('S0')!.name, 'Me');
      expect(c.recognizer.stateOf('S0'), RecognitionState.confirmed);

      c.clearConversation();
      expect(c.speakers.meSpeakerId, 'S0');
      expect(c.speaker('S0')!.name, 'Me');
      expect(c.recognizer.stateOf('S0'), RecognitionState.confirmed);
    });

    test('no Me voice, no Me speaker', () async {
      final h = await start(withMe: false);
      expect(h.controller.speakers.meSpeakerId, isNull);
      h.controller.clearConversation();
      expect(h.controller.speakers.meSpeakerId, isNull);
    });

    test('a spoken answer is not shown or narrated, and is confirmed aloud', () async {
      final h = await start();
      final c = h.controller;
      await say(h, 'NEW1', 'Hello');
      expect(c.utterances.length, 1);
      final grandma = c.utterances.single.speakerId;
      expect(c.recognizer.stateOf(grandma), RecognitionState.whoIsThis);

      c.recognizer.askedAloud(grandma);
      h.narrator.spoken.clear();
      await say(h, 'S0', "It's Grandma.");
      expect(c.utterances.length, 1);
      expect(h.narrator.spoken, ['Saved Grandma']);
      expect(c.family.people.single.name, 'Grandma');
      expect(c.speaker(grandma)!.personId, c.family.people.single.id);

      // Me's ordinary lines are shown as Me.
      await say(h, 'S0', 'How are you?');
      expect(c.utterances.length, 2);
      expect(c.speaker(c.utterances.last.speakerId)!.name, 'Me');
    });

    test('a new voice that only answered is not asked about', () async {
      final h = await start(withMe: false);
      final c = h.controller;
      await say(h, 'NEW1', 'Hello');
      final grandma = c.utterances.single.speakerId;
      c.listenForAnswer(grandma);
      await say(h, 'NEW1', 'This is Grandma'); // the user's own voice, never heard before
      expect(c.utterances.length, 1);
      expect(c.speaker(grandma)!.name, 'Grandma');
      expect(c.recognizer.awaiting, isEmpty);
    });

    test('listen for answer starts listening', () async {
      final h = await start(withMe: false);
      final c = h.controller;
      await say(h, 'NEW1', 'Hello');
      await c.stop();
      c.listenForAnswer(c.utterances.single.speakerId);
      await pumpEventQueue();
      expect(c.isListening, isTrue);
      expect(c.recognizer.answerMode, AnswerMode.anyVoice);
    });
  });

  group('answer windows follow when words were spoken', () {
    final t0 = DateTime(2030, 1, 1, 10);

    Future<({Harness h, DateTime Function() clock, void Function(Duration) at})> rig({bool withMe = false}) async {
      var now = t0;
      final family = FamilyStore.inMemory();
      if (withMe) await family.setMe(Int16List(3 * 16000));
      final h = Harness(family: family, clock: () => now);
      h.controller.settings.speakOnSpeaker = true;
      h.translation.gateTranslations = true;
      await h.controller.init();
      await h.controller.start();
      return (h: h, clock: () => now, at: (Duration d) => now = t0.add(d));
    }

    AudioChunk chunkAt(Duration d) => AudioChunk(
          samples: Int16List.fromList(List.generate(16000 * 2, (i) => (i * 37) % 2000 - 1000)),
          startedAt: t0.add(d),
        );

    /// Queues a chunk recorded at [d]; returns a function that releases its translation.
    Future<Future<void> Function(String speaker, String english)> record(Harness h, Duration d) async {
      h.capture.chunkController.add(chunkAt(d));
      await pumpEventQueue();
      final gate = h.translation.pendingTranslations.last;
      return (speaker, english) async {
        h.translation.result = [TranslatedSegment(speaker: speaker, khmer: '', english: english)];
        gate.complete();
        await pumpEventQueue();
      };
    }

    /// A first speaker S1 with a "Who is this?" prompt.
    Future<String> stranger(Harness h) async {
      final release = await record(h, Duration.zero);
      await release('NEW1', 'Hello');
      final id = h.controller.utterances.last.speakerId;
      expect(h.controller.recognizer.stateOf(id), RecognitionState.whoIsThis);
      return id;
    }

    test('(a) speech recorded before the 🎤 tap is not the answer', () async {
      final r = await rig();
      final c = r.h.controller;
      final s1 = await stranger(r.h);

      final before = await record(r.h, const Duration(seconds: 1)); // in flight
      r.at(const Duration(seconds: 2));
      c.listenForAnswer(s1);
      await before('S1', "It's Grandma");
      expect(c.utterances.length, 2);
      expect(c.speaker(s1)!.name, isNot('Grandma'));
      expect(c.recognizer.answerMode, AnswerMode.anyVoice);

      final after = await record(r.h, const Duration(seconds: 3));
      await after('S1', "It's Grandma");
      expect(c.utterances.length, 2);
      expect(c.speaker(s1)!.name, 'Grandma');
    });

    test('(b) a Me line in flight when the question was asked is not the answer', () async {
      final r = await rig(withMe: true);
      final c = r.h.controller;
      final s1 = await stranger(r.h);

      final before = await record(r.h, const Duration(seconds: 1));
      r.at(const Duration(seconds: 2));
      c.askedAloud(s1);
      await before('S0', 'No');
      expect(c.utterances.length, 2);
      expect(c.recognizer.stateOf(s1), RecognitionState.whoIsThis);
      expect(r.h.narrator.spoken, isNot(contains("Sorry, I didn't catch that")));
      expect(c.recognizer.answerMode, AnswerMode.meOnly);
    });

    test('(c) a reply spoken inside the window but translated after it still counts', () async {
      final r = await rig(withMe: true);
      final c = r.h.controller;
      final s1 = await stranger(r.h);
      c.askedAloud(s1);

      r.at(const Duration(seconds: 9));
      final reply = await record(r.h, const Duration(seconds: 9));
      r.at(const Duration(seconds: 12));
      expect(c.recognizer.answerMode, AnswerMode.none); // closed for new speech
      await reply('S0', "It's Grandma");
      expect(c.utterances.length, 1);
      expect(c.speaker(s1)!.name, 'Grandma');
      expect(r.h.narrator.spoken.last, 'Saved Grandma');

      // Speech that starts after the deadline is ordinary conversation.
      c.askedAloud(s1); // no prompt any more: nothing opens
      final late = await record(r.h, const Duration(seconds: 13));
      await late('S0', 'Yes');
      expect(c.utterances.length, 2);
    });

    test('speech after the deadline closes the window and is shown', () async {
      final r = await rig(withMe: true);
      final c = r.h.controller;
      final s1 = await stranger(r.h);
      c.askedAloud(s1);
      r.at(const Duration(seconds: 11));
      final late = await record(r.h, const Duration(seconds: 11));
      await late('S0', "It's Grandma");
      expect(c.utterances.length, 2);
      expect(c.recognizer.stateOf(s1), RecognitionState.whoIsThis);
    });
  });
}

