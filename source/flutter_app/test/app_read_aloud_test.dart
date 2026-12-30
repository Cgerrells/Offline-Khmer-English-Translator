import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/ondevice/language_lock.dart';
import 'package:khmer_translator/ai/translation_types.dart';
import 'package:khmer_translator/app/translator_controller.dart';
import 'package:khmer_translator/audio/audio_chunk.dart';
import 'package:khmer_translator/audio/output_route.dart';
import 'package:khmer_translator/storage/family_store.dart';
import 'package:khmer_translator/tts/narrator.dart';
import 'package:khmer_translator/tts/speech_engine.dart';

import 'fakes.dart';

const _rate = 16000;

/// [seconds] of audio whose values depend on [seed], so different voices are told apart.
Int16List _voice(double seconds, int seed) =>
    Int16List.fromList(List.generate((seconds * _rate).round(), (i) => (i * seed) % 2000 - 1000));

AudioChunk _chunk({double seconds = 2, int seed = 37}) =>
    AudioChunk(samples: _voice(seconds, seed), startedAt: DateTime.now()); // real clock

const _headphones = OutputRoute(RouteKind.headphones, 'Headphones');
const _speakerRoute = OutputRoute(RouteKind.speaker, 'Phone speaker');

/// Longer than the narrator's 150 ms pause between lines.
Future<void> _gap() => Future<void>.delayed(const Duration(milliseconds: 200));

/// A [SpeechEngine] that records every speak call and completes each one only when the
/// test says so, so the narrator's queue can be observed line by line.
class FakeSpeechEngine implements SpeechEngine {
  bool khmerVoice = true;
  bool englishVoice = true;

  final List<FakeEngineCall> calls = [];
  final List<Completer<void>> _open = [];
  int stops = 0;

  @override
  bool canSpeak({required bool khmer}) => khmer ? khmerVoice : englishVoice;

  @override
  Future<void> load() async {}

  @override
  Future<void> speak(String text,
      {required bool khmer, required double speed, required bool onTabletSpeaker}) {
    final c = Completer<void>();
    calls.add(FakeEngineCall(text, khmer: khmer, speed: speed, onTabletSpeaker: onTabletSpeaker));
    _open.add(c);
    return c.future;
  }

  @override
  Future<void> stop() async {
    stops++;
    finishAll();
  }

  /// Completes the speak call currently in progress.
  void finishCurrent() {
    if (_open.isNotEmpty) _open.removeAt(0).complete();
  }

  /// Completes every speak call still waiting, then lets the narrator's queue move on
  /// (it waits a short gap between lines).
  Future<void> finishAll() async {
    final open = List.of(_open);
    _open.clear();
    for (final c in open) {
      c.complete();
    }
    await _gap();
  }
}

class FakeEngineCall {
  FakeEngineCall(this.text,
      {required this.khmer, required this.speed, required this.onTabletSpeaker});
  final String text;
  final bool khmer;
  final double speed;
  final bool onTabletSpeaker;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('controller read-aloud rules', () {
    Future<Harness> start({
      OutputRoute route = const OutputRoute(RouteKind.speaker, 'Phone speaker'),
      bool speakAloud = true,
      bool speakOnSpeaker = false,
      bool khmerWithHeadphones = true,
      FamilyStore? family,
    }) async {
      final h = Harness(family: family);
      h.routes.route = route;
      h.controller.settings.speakAloud = speakAloud;
      h.controller.settings.speakOnSpeaker = speakOnSpeaker;
      h.controller.settings.khmerWithHeadphones = khmerWithHeadphones;
      await h.controller.init();
      await h.controller.start();
      return h;
    }

    Future<void> say(Harness h, String speaker, String english,
        {String khmer = '', bool fromEnglish = false, double seconds = 2, int seed = 37}) async {
      h.translation.result = [
        TranslatedSegment(speaker: speaker, khmer: khmer, english: english, fromEnglish: fromEnglish),
      ];
      h.capture.chunkController.add(_chunk(seconds: seconds, seed: seed));
      await pumpEventQueue();
    }

    test('by default the regular screen is silent and the split screen speaks', () async {
      final h = Harness();
      h.routes.route = _speakerRoute;
      h.narrator.canSpeakKhmer = true;
      await h.controller.init();
      await h.controller.start();
      await say(h, 'NEW1', 'Hello there');
      expect(h.narrator.lines, isEmpty);

      h.controller.settings.faceToFace = true;
      await pumpEventQueue();
      await h.controller.talk(SpokenLanguage.khmer);
      await say(h, 'NEW1', 'Good morning');
      await h.controller.talk(SpokenLanguage.english);
      await say(h, 'NEW2', 'Thank you', khmer: 'KH', fromEnglish: true);
      expect(h.narrator.lines.map((l) => (l.khmer, l.onTabletSpeaker)), [(false, true), (true, true)]);

      h.controller.settings.speakFaceToFace = false;
      await say(h, 'NEW2', 'See you', khmer: 'KH2', fromEnglish: true);
      expect(h.narrator.lines, hasLength(2), reason: 'it can be turned off');
      await h.controller.stop();
    });

    test('by default headphones get English and the speaker gets Khmer, on both screens', () async {
      final h = Harness();
      h.routes.route = _headphones;
      h.narrator.canSpeakKhmer = true;
      await h.controller.init();
      await h.controller.start();
      Future<void> both() async {
        await say(h, 'NEW1', 'Hello there');
        await say(h, 'NEW2', 'Thank you', khmer: 'KH', fromEnglish: true);
      }

      await both();
      h.controller.settings.faceToFace = true;
      await pumpEventQueue();
      await h.controller.talk(SpokenLanguage.khmer);
      await both();
      expect(h.narrator.lines.map((l) => (l.khmer, l.onTabletSpeaker)),
          [(false, false), (true, true), (false, false), (true, true)]);
      await h.controller.stop();
    });

    test('leaving the split screen stops its voice, so the regular screen hears again', () async {
      final h = Harness();
      h.routes.route = _speakerRoute;
      await h.controller.init();
      h.controller.settings.faceToFace = true;
      await pumpEventQueue();
      h.narrator.holdLines = true;
      await h.controller.talk(SpokenLanguage.khmer);
      await say(h, 'NEW1', 'Good morning');
      final before = h.narrator.stops;
      h.controller.settings.faceToFace = false;
      await pumpEventQueue();
      expect(h.narrator.stops, greaterThan(before));
      await h.controller.start();
      expect(h.capture.paused, isFalse);
      await h.controller.stop();
    });

    test('headphones in and speakAloud on: English goes to the earbuds', () async {
      final h = await start(route: _headphones);
      await say(h, 'NEW1', 'Hello there');
      expect(h.narrator.lines, hasLength(1));
      expect(h.narrator.lines.single.text, contains('Hello there'));
      expect(h.narrator.lines.single.onTabletSpeaker, isFalse);
      expect(h.narrator.lines.single.khmer, isFalse);
      await h.controller.stop();
    });

    test('speaker route with speakOnSpeaker: English goes to the built-in speaker', () async {
      final h = await start(route: _speakerRoute, speakOnSpeaker: true);
      await say(h, 'NEW1', 'Hello there');
      expect(h.narrator.lines, hasLength(1));
      expect(h.narrator.lines.single.text, contains('Hello there'));
      expect(h.narrator.lines.single.onTabletSpeaker, isTrue);
      await h.controller.stop();
    });

    test('headphones with speakOnSpeaker: English stays on the earbuds, Khmer on the speaker', () async {
      final h = await start(route: _headphones, speakOnSpeaker: true);
      h.narrator.canSpeakKhmer = true;
      await say(h, 'NEW1', 'Hello there');
      expect(h.narrator.lines, hasLength(1));
      expect(h.narrator.lines.single.text, contains('Hello there'));
      expect(h.narrator.lines.single.khmer, isFalse);
      expect(h.narrator.lines.single.onTabletSpeaker, isFalse);

      // English speech: its Khmer translation is read aloud on the built-in speaker.
      await say(h, 'NEW2', 'Good morning', khmer: 'KHMER', fromEnglish: true, seed: 53);
      expect(h.narrator.lines, hasLength(2));
      expect(h.narrator.lines.last.text, 'KHMER');
      expect(h.narrator.lines.last.khmer, isTrue);
      expect(h.narrator.lines.last.onTabletSpeaker, isTrue);
      await h.controller.stop();
    });

    test('headphones with defaults: Khmer translation is spoken on the tablet speaker', () async {
      final h = await start(route: _headphones);
      h.narrator.canSpeakKhmer = true;
      await say(h, 'NEW1', 'Hello there');
      expect(h.narrator.lines, hasLength(1));
      expect(h.narrator.lines.single.text, contains('Hello there'));
      expect(h.narrator.lines.single.khmer, isFalse);
      expect(h.narrator.lines.single.onTabletSpeaker, isFalse);

      // English speech: its Khmer translation is read aloud on the built-in speaker.
      await say(h, 'NEW2', 'Good morning', khmer: 'KHMER', fromEnglish: true, seed: 53);
      expect(h.narrator.lines, hasLength(2));
      expect(h.narrator.lines.last.text, 'KHMER');
      expect(h.narrator.lines.last.khmer, isTrue);
      expect(h.narrator.lines.last.onTabletSpeaker, isTrue);
      await h.controller.stop();
    });

    test('headphones with khmerWithHeadphones off: Khmer is not spoken, even with speakOnSpeaker on', () async {
      final h = await start(route: _headphones, speakOnSpeaker: true, khmerWithHeadphones: false);
      h.narrator.canSpeakKhmer = true;
      await say(h, 'NEW1', 'Good morning', khmer: 'KHMER', fromEnglish: true);
      expect(h.narrator.lines, isEmpty);
      await h.controller.stop();
    });

    test('no headphones with khmerWithHeadphones on and speakAloud off: Khmer is not spoken', () async {
      final h = await start(route: _speakerRoute, speakAloud: false, khmerWithHeadphones: true);
      h.narrator.canSpeakKhmer = true;
      await say(h, 'NEW1', 'Good morning', khmer: 'KHMER', fromEnglish: true);
      expect(h.narrator.lines, isEmpty);
      await h.controller.stop();
    });

    test('turning khmerWithHeadphones off stops Khmer on the tablet, not English in the headphones', () async {
      final h = await start(route: _headphones);
      h.narrator.canSpeakKhmer = true;
      h.narrator.holdLines = true;
      await say(h, 'NEW1', 'Good morning', khmer: 'KHMER', fromEnglish: true);
      expect(h.narrator.lines, hasLength(1));
      expect(h.narrator.lines.single.text, 'KHMER');
      expect(h.narrator.lines.single.onTabletSpeaker, isTrue);

      h.controller.settings.khmerWithHeadphones = false;
      expect(h.narrator.stops, greaterThan(0));

      // English playing in the headphones is not stopped by it.
      h.controller.settings.khmerWithHeadphones = true;
      await say(h, 'NEW2', 'Hello there', seed: 53);
      expect(h.narrator.lines, hasLength(2));
      expect(h.narrator.lines.last.khmer, isFalse);
      expect(h.narrator.lines.last.onTabletSpeaker, isFalse);
      final stops = h.narrator.stops;
      h.controller.settings.khmerWithHeadphones = false;
      expect(h.narrator.stops, stops);
      await h.controller.stop();
    });

    test('speakAloud off with speakOnSpeaker on: English still goes to the built-in speaker', () async {
      final h = await start(route: _headphones, speakAloud: false, speakOnSpeaker: true);
      await say(h, 'NEW1', 'Hello there');
      expect(h.narrator.lines, hasLength(1));
      expect(h.narrator.lines.single.text, contains('Hello there'));
      expect(h.narrator.lines.single.onTabletSpeaker, isTrue);
      await h.controller.stop();
    });

    test("the user's own English line is not read back, but its Khmer translation is, without a name",
        () async {
      final family = FamilyStore.inMemory();
      await family.setMe(_voice(3, 11));
      final h = await start(family: family, speakOnSpeaker: true);
      h.narrator.canSpeakKhmer = true;
      await say(h, 'S0', 'How are you?', khmer: 'KHMER', fromEnglish: true, seed: 11);
      expect(h.controller.utterances.single.english, 'How are you?');
      // The English line itself is never read back, and the Khmer line carries no name.
      expect(h.narrator.spoken, ['KHMER']);
      expect(h.narrator.lines.single.khmer, isTrue);
      expect(h.narrator.lines.single.text, isNot(contains('Me')));
      expect(h.narrator.lines.single.text, isNot(contains(':')));
      await h.controller.stop();
    });

    test('canPlay: false without a translation, false without a Khmer voice', () async {
      final h = await start();
      final c = h.controller;
      Utterance line({required String khmer, required String english, bool fromEnglish = false}) =>
          Utterance(
              id: 1,
              speakerId: 'S1',
              khmer: khmer,
              english: english,
              time: DateTime.now(),
              fromEnglish: fromEnglish);
      final toEnglish = line(khmer: 'KHMER', english: 'Hello');
      final toKhmer = line(khmer: 'KHMER', english: 'Good morning', fromEnglish: true);

      // An English voice only.
      expect(c.canPlay(toEnglish), isTrue);
      expect(c.canPlay(toKhmer), isFalse);

      h.narrator.canSpeakKhmer = true;
      expect(c.canPlay(toKhmer), isTrue);
      expect(c.canPlay(line(khmer: '', english: 'Hi', fromEnglish: true)), isFalse);
      expect(c.canPlay(line(khmer: 'KHMER', english: '')), isFalse);

      h.narrator.canSpeakEnglish = false;
      expect(c.canPlay(toEnglish), isFalse);
      await c.stop();
    });

    test('togglePlay reads on the built-in speaker with both settings off; pressing again stops', () async {
      final h = await start(route: _speakerRoute, speakAloud: false, speakOnSpeaker: false);
      h.narrator.holdLines = true;
      final c = h.controller;
      final u = Utterance(
          id: 1, speakerId: 'S1', khmer: '', english: 'Hello there', time: DateTime.now());

      c.togglePlay(u);
      expect(c.playingUtteranceId, 1);
      expect(h.narrator.lines, hasLength(1));
      expect(h.narrator.lines.single.text, 'Hello there');
      expect(h.narrator.lines.single.onTabletSpeaker, isTrue);

      c.togglePlay(u); // same card again: stop
      expect(c.playingUtteranceId, isNull);
      await c.stop();
    });

    test('togglePlay on another card moves playingUtteranceId', () async {
      final h = await start(route: _speakerRoute, speakAloud: false, speakOnSpeaker: false);
      h.narrator.holdLines = true;
      final c = h.controller;
      final first = Utterance(
          id: 1, speakerId: 'S1', khmer: '', english: 'Hello there', time: DateTime.now());
      final second = Utterance(
          id: 2, speakerId: 'S2', khmer: '', english: 'Good morning', time: DateTime.now());

      c.togglePlay(first);
      expect(c.playingUtteranceId, 1);
      c.togglePlay(second);
      expect(c.playingUtteranceId, 2);
      expect(h.narrator.lines.map((l) => l.text), ['Hello there', 'Good morning']);
      await c.stop();
    });

    test('a finished line clears playingUtteranceId', () async {
      final h = await start(route: _speakerRoute, speakAloud: false, speakOnSpeaker: false);
      h.narrator.holdLines = true;
      final c = h.controller;
      final u = Utterance(
          id: 1, speakerId: 'S1', khmer: '', english: 'Hello there', time: DateTime.now());

      c.togglePlay(u);
      expect(c.playingUtteranceId, 1);
      h.narrator.finishAll();
      await pumpEventQueue();
      expect(c.playingUtteranceId, isNull);
      await c.stop();
    });

    test('an older line finishing does not clear the newer id', () async {
      final h = await start(route: _speakerRoute, speakAloud: false, speakOnSpeaker: false);
      h.narrator.holdLines = true;
      final c = h.controller;
      final first = Utterance(
          id: 1, speakerId: 'S1', khmer: '', english: 'Hello there', time: DateTime.now());
      final second = Utterance(
          id: 2, speakerId: 'S2', khmer: '', english: 'Good morning', time: DateTime.now());

      c.togglePlay(first);
      c.togglePlay(second);
      expect(c.playingUtteranceId, 2);

      // The first line's onDone fires late (its voice finished after the switch).
      h.narrator.finishHeld(0);
      await pumpEventQueue();
      expect(c.playingUtteranceId, 2);

      h.narrator.finishAll();
      await pumpEventQueue();
      expect(c.playingUtteranceId, isNull);
      await c.stop();
    });
  });

  group('narrator with a fake speech engine', () {
    test('the engine speaks both Khmer and English lines', () async {
      final engine = FakeSpeechEngine();
      final n = Narrator(engine: engine);
      await n.init();

      unawaited(n.speak('ENGLISH', 0));
      await pumpEventQueue();
      expect(engine.calls, hasLength(1));
      expect(engine.calls.single.text, 'ENGLISH');
      expect(engine.calls.single.khmer, isFalse);
      await engine.finishAll();

      unawaited(n.speak('KHMER', 0, khmer: true));
      await pumpEventQueue();
      expect(engine.calls, hasLength(2));
      expect(engine.calls.last.text, 'KHMER');
      expect(engine.calls.last.khmer, isTrue);
      await engine.finishAll();
      n.dispose();
    });

    test('lines are spoken in order', () async {
      final engine = FakeSpeechEngine();
      final n = Narrator(engine: engine);
      await n.init();

      unawaited(n.speak('ONE', 0));
      unawaited(n.speak('TWO', 0));
      unawaited(n.speak('THREE', 0));
      await pumpEventQueue();
      expect(engine.calls.map((c) => c.text), ['ONE']);

      await engine.finishAll();
      expect(engine.calls.map((c) => c.text), ['ONE', 'TWO']);

      await engine.finishAll();
      expect(engine.calls.map((c) => c.text), ['ONE', 'TWO', 'THREE']);

      await engine.finishAll();
      expect(n.isSpeaking, isFalse);
      n.dispose();
    });

    test('stop() directly followed by speak() speaks the new line', () async {
      final engine = FakeSpeechEngine();
      final n = Narrator(engine: engine);
      await n.init();

      unawaited(n.speak('OLD', 0));
      await pumpEventQueue();
      expect(engine.calls.map((c) => c.text), ['OLD']);

      unawaited(n.stop()); // not awaited: the play button doesn't wait either
      unawaited(n.speak('NEW', 0));
      await pumpEventQueue();
      expect(engine.calls.map((c) => c.text), ['OLD', 'NEW']);
      expect(engine.stops, greaterThan(0));

      await engine.finishAll();
      expect(n.isSpeaking, isFalse);
      n.dispose();
    });

    test('Khmer without an engine voice is skipped and its onDone still runs', () async {
      final engine = FakeSpeechEngine()..khmerVoice = false;
      final n = Narrator(engine: engine);
      await n.init();

      var done = false;
      unawaited(n.speak('KHMER', 0, khmer: true, onDone: () => done = true));
      await pumpEventQueue();
      expect(engine.calls, isEmpty); // no engine voice for Khmer: nothing spoken
      expect(done, isTrue);
      await _gap();
      expect(n.isSpeaking, isFalse);
      n.dispose();
    });

    test('isSpeakingOnTabletSpeaker follows the current line', () async {
      final engine = FakeSpeechEngine();
      final n = Narrator(engine: engine);
      await n.init();

      unawaited(n.speak('EARBUDS', 0));
      await pumpEventQueue();
      expect(n.isSpeaking, isTrue);
      expect(n.isSpeakingOnTabletSpeaker, isFalse);

      await engine.finishAll();

      unawaited(n.speak('SPEAKER', 0, onTabletSpeaker: true));
      await pumpEventQueue();
      expect(n.isSpeaking, isTrue);
      expect(n.isSpeakingOnTabletSpeaker, isTrue);

      await engine.finishAll();
      expect(n.isSpeaking, isFalse);
      n.dispose();
    });

    test('speed 0.6 / 1.0 / 1.6 for slider values 0 / 0.5 / 1', () async {
      final engine = FakeSpeechEngine();
      final n = Narrator(engine: engine);
      await n.init();

      n.rate = 0.0;
      unawaited(n.speak('SLOW', 0));
      await pumpEventQueue();
      expect(engine.calls.single.speed, closeTo(0.6, 1e-9));
      await engine.finishAll();

      n.rate = 0.5;
      unawaited(n.speak('NORMAL', 0));
      await pumpEventQueue();
      expect(engine.calls.last.speed, closeTo(1.0, 1e-9));
      await engine.finishAll();

      n.rate = 1.0;
      unawaited(n.speak('FAST', 0));
      await pumpEventQueue();
      expect(engine.calls.last.speed, closeTo(1.6, 1e-9));
      await engine.finishAll();
      n.dispose();
    });
  });
}
