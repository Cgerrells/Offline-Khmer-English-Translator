import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/ondevice/fix_helper.dart';
import 'package:khmer_translator/ai/translation_types.dart';
import 'package:khmer_translator/audio/audio_chunk.dart';
import 'package:khmer_translator/storage/conversation_store.dart';
import 'package:khmer_translator/storage/correction_store.dart';
import 'package:khmer_translator/storage/family_store.dart';
import 'package:khmer_translator/storage/recording_store.dart';
import 'package:khmer_translator/tts/offline_speech_engine.dart';

import 'fakes.dart';

Int16List _voice(double seconds, int seed) =>
    Int16List.fromList(List.generate((seconds * 16000).round(), (i) => (i * seed) % 2000 - 1000));

final DateTime _t1 = DateTime(2024, 5, 6, 7, 8, 9, 111);
final DateTime _t2 = DateTime(2024, 5, 6, 7, 9, 10, 222);

// Khmer words, as \u escapes: the wrong words heard, and the corrected sentence.
const _heard = '\u179f\u17b6\u179a\u17b8\u179b\u17b6\u1794\u17d2\u1793\u17c1\u17c7';
const _fixed = '\u179f\u17b8\u179b\u17b6\u1794\u17d2\u1793\u17c1\u17c7\u1798\u17c1\u1793';
// One more word than _fixed: a different whole sentence.
const _fixedPlusWord = '$_fixed\u1793\u17b7\u17c1\u17c9';
// The Khmer meaning of the English correction below.
const _khmerMeaning = '\u1798\u17b8\u179a\u17b8\u1793\u17b6\u1793\u1798\u17b6\u1793\u179a\u17d2\u17b8';

class FakeClipPlayer implements SpeechPlayer {
  int plays = 0;

  @override
  Future<bool> play(Stream<Float32List> slices, int sampleRate,
      {required bool onTabletSpeaker, required bool offHeadphones}) async {
    plays++;
    return true;
  }

  @override
  Future<void> stop() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late Directory recDir;
  late Directory clipsDir;
  late ConversationStore store;
  late RecordingStore recordings;
  late CorrectionStore corrections;
  final harnesses = <Harness>[];

  setUp(() {
    dir = Directory.systemTemp.createTempSync('app_fix_line_test');
    recDir = Directory('${dir.path}${Platform.pathSeparator}recordings');
    clipsDir = Directory('${dir.path}${Platform.pathSeparator}fix_clips');
    store = ConversationStore(file: File('${dir.path}${Platform.pathSeparator}conversation.json'));
    recordings = RecordingStore(directory: recDir);
    corrections = CorrectionStore(
      file: File('${dir.path}${Platform.pathSeparator}corrections.json'),
      clips: clipsDir,
    );
  });

  tearDown(() async {
    for (final h in harnesses) {
      h.controller.dispose();
    }
    harnesses.clear();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    if (dir.existsSync()) {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  Future<Harness> open({bool listen = true}) async {
    final h = Harness(
      family: FamilyStore.inMemory(),
      conversation: store,
      recordings: recordings,
      corrections: corrections,
      clipPlayer: FakeClipPlayer(),
      saved: await store.read(),
    );
    harnesses.add(h);
    await h.controller.init();
    if (listen) await h.controller.start();
    return h;
  }

  /// Waits for the stores' queued calls.
  Future<void> settle() async {
    await recordings.add('../refused', Uint8List(0));
    await corrections.keepClip(999999, Uint8List(0));
  }

  /// Waits until the "Say it again" mic is really open.
  Future<void> micOpen(Harness h) async {
    for (var i = 0; i < 100 && !h.capture.running; i++) {
      await pumpEventQueue();
    }
    expect(h.capture.running, isTrue);
  }

  Future<AudioChunk> say(Harness h, List<TranslatedSegment> segments, DateTime at,
      {int seed = 37}) async {
    h.translation.result = segments;
    final chunk = AudioChunk(samples: _voice(2, seed), startedAt: at);
    h.capture.chunkController.add(chunk);
    await pumpEventQueue();
    await settle();
    return chunk;
  }

  test('a fixed sentence heard again shows the fix, is marked and counted', () async {
    final h = await open();
    await say(h, [TranslatedSegment(speaker: 'NEW1', khmer: _heard, english: 'Wrong words')], _t1);
    final undo = h.controller.applyFix(
      h.controller.utterances.single.id,
      said: _fixed,
      meaning: 'Right words',
      fromEnglish: false,
      remember: true,
    );
    expect(undo, isNotNull);
    expect(h.controller.utterances.single.english, 'Right words');
    expect(h.controller.utterances.single.fixed, isTrue);

    await say(h, [TranslatedSegment(speaker: 'NEW1', khmer: _fixed, english: 'Wrong words')], _t2,
        seed: 53);
    expect(h.controller.utterances, hasLength(2));
    final last = h.controller.utterances.last;
    expect(last.english, 'Right words');
    expect(last.fixed, isTrue);
    expect(corrections.all.single.timesUsed, 1);
  });

  test('one word more is a different sentence: no fix', () async {
    final h = await open();
    await say(h, [TranslatedSegment(speaker: 'NEW1', khmer: _heard, english: 'Wrong words')], _t1);
    h.controller.applyFix(h.controller.utterances.single.id,
        said: _fixed, meaning: 'Right words', fromEnglish: false, remember: true);

    await say(h, [TranslatedSegment(speaker: 'NEW1', khmer: _fixedPlusWord, english: 'Wrong words')],
        _t2, seed: 53);
    final last = h.controller.utterances.last;
    expect(last.english, 'Wrong words');
    expect(last.fixed, isFalse);
  });

  test('a hearing fix does not change a later line with the old wrong words', () async {
    final h = await open();
    await say(h, [TranslatedSegment(speaker: 'NEW1', khmer: _heard, english: 'Wrong words')], _t1);
    h.controller.applyFix(h.controller.utterances.single.id,
        said: _fixed, meaning: 'Right words', fromEnglish: false, remember: true);

    await say(h, [TranslatedSegment(speaker: 'NEW1', khmer: _heard, english: 'Wrong words')], _t2,
        seed: 53);
    final last = h.controller.utterances.last;
    expect(last.english, 'Wrong words');
    expect(last.khmer, _heard);
    expect(last.fixed, isFalse);
  });

  test('a fix of an English line', () async {
    final h = await open();
    await say(h,
        [
          TranslatedSegment(
              speaker: 'NEW1', khmer: _heard, english: 'How are you', fromEnglish: true)
        ],
        _t1);
    final id = h.controller.utterances.single.id;
    h.controller.applyFix(id,
        said: 'How are you', meaning: _khmerMeaning, fromEnglish: true, remember: true);
    final fixedLine = h.controller.utterances.single;
    expect(fixedLine.english, 'How are you');
    expect(fixedLine.khmer, _khmerMeaning);
    expect(fixedLine.fixed, isTrue);

    await say(h,
        [
          TranslatedSegment(
              speaker: 'NEW1', khmer: _heard, english: 'How are you', fromEnglish: true)
        ],
        _t2, seed: 53);
    final last = h.controller.utterances.last;
    expect(last.khmer, _khmerMeaning);
    expect(last.fixed, isTrue);
  });

  test('an unclear line becomes a real one', () async {
    final h = await open();
    await say(h, [TranslatedSegment(speaker: 'NEW1', khmer: '', english: '')], _t1);
    expect(h.controller.utterances.single.english, '(Unclear)');

    h.controller.applyFix(h.controller.utterances.single.id,
        said: _fixed, meaning: 'Right words', fromEnglish: false, remember: true);
    final line = h.controller.utterances.single;
    expect(line.english, 'Right words');
    expect(line.fixed, isTrue);
    // An unclear line taught nothing wrong: the fix records no heard words.
    expect(corrections.all.single.heard, '');
  });

  test('remember: false saves nothing', () async {
    final h = await open();
    await say(h, [TranslatedSegment(speaker: 'NEW1', khmer: _heard, english: 'Wrong words')], _t1);
    h.controller.applyFix(h.controller.utterances.single.id,
        said: _fixed, meaning: 'Right words', fromEnglish: false, remember: false);
    expect(h.controller.utterances.single.english, 'Right words');
    expect(h.controller.utterances.single.fixed, isTrue);
    expect(corrections.all, isEmpty);
  });

  test('undo brings back the line, and the older fix', () async {
    final h = await open();
    await say(h, [TranslatedSegment(speaker: 'NEW1', khmer: _fixed, english: 'Wrong words')], _t1);
    await say(h, [TranslatedSegment(speaker: 'NEW1', khmer: _fixed, english: 'Wrong words')], _t2,
        seed: 53);
    final first = h.controller.utterances.first.id;
    final second = h.controller.utterances.last.id;

    h.controller.applyFix(first,
        said: _fixed, meaning: 'First meaning', fromEnglish: false, remember: true);
    final undo2 = h.controller.applyFix(second,
        said: _fixed, meaning: 'Second meaning', fromEnglish: false, remember: true);

    h.controller.undoFix(undo2!);
    final line = h.controller.utterances.firstWhere((u) => u.id == second);
    expect(line.english, 'Wrong words');
    expect(line.fixed, isFalse);
    // The replaced fix is back.
    expect(corrections.all.single.meaning, 'First meaning');
  });

  test('sayAgain adds no line, no speaker and no pending work', () async {
    final h = await open();
    final speakersBefore = h.controller.speakers.speakers.length;
    h.translation.heardOnce =
        const HeardOnce(said: _fixed, meaning: 'Right words', fromEnglish: false);
    await h.controller.beginFix();
    final heard = h.controller.sayAgain();
    await micOpen(h);
    final chunk = AudioChunk(samples: _voice(2, 37), startedAt: _t1);
    h.capture.chunkController.add(chunk);
    final result = await heard;

    expect(result?.meaning, 'Right words');
    expect(h.translation.onceClips, [chunk.toWav()]);
    expect(h.controller.utterances, isEmpty);
    expect(h.controller.speakers.speakers.length, speakersBefore);
    expect(h.controller.pendingCount, 0);
  });

  test('nobody speaks gives null', () async {
    final h = await open();
    h.controller.sayAgainLimit = const Duration(milliseconds: 50);
    await h.controller.beginFix();
    expect(await h.controller.sayAgain(), isNull);
  });

  test('the clip in progress when the screen opens still becomes a line', () async {
    final h = await open();
    h.translation.gateTranslations = true;
    h.translation.result = [TranslatedSegment(speaker: 'NEW1', khmer: _heard, english: 'Wrong words')];
    h.capture.chunkController.add(AudioChunk(samples: _voice(2, 37), startedAt: _t1));
    await pumpEventQueue(); // translation is waiting at the gate
    await h.controller.beginFix();
    for (final c in h.translation.pendingTranslations) {
      c.complete();
    }
    await pumpEventQueue();
    expect(h.controller.utterances, hasLength(1));
    expect(h.controller.utterances.single.english, 'Wrong words');
  });

  test('listening starts again after endFix only when it was on', () async {
    final h = await open();
    expect(h.controller.isListening, isTrue);
    await h.controller.beginFix();
    expect(h.controller.isListening, isFalse);
    await h.controller.endFix();
    expect(h.controller.isListening, isTrue);

    final h2 = await open(listen: false);
    expect(h2.controller.isListening, isFalse);
    await h2.controller.beginFix();
    await h2.controller.endFix();
    expect(h2.controller.isListening, isFalse);
  });

  test('the line deleted meanwhile: the fix does nothing', () async {
    final h = await open();
    await say(h, [TranslatedSegment(speaker: 'NEW1', khmer: _heard, english: 'Wrong words')], _t1);
    final id = h.controller.utterances.single.id;
    h.controller.deleteUtterance(id);
    expect(
        h.controller.applyFix(id,
            said: _fixed, meaning: 'Right words', fromEnglish: false, remember: true),
        isNull);
    expect(corrections.all, isEmpty);
  });

  test('fixed survives save and restore', () async {
    final h = await open();
    await say(h, [TranslatedSegment(speaker: 'NEW1', khmer: _heard, english: 'Wrong words')], _t1);
    h.controller.applyFix(h.controller.utterances.single.id,
        said: _fixed, meaning: 'Right words', fromEnglish: false, remember: true);
    await h.controller.saveNow();
    await settle();

    final h2 = Harness(
      family: FamilyStore.inMemory(),
      conversation: store,
      recordings: recordings,
      corrections: corrections,
      saved: await store.read(),
    );
    harnesses.add(h2);
    await h2.controller.init();
    final line = h2.controller.utterances.single;
    expect(line.english, 'Right words');
    expect(line.fixed, isTrue);
  });

  test('clearing the conversation keeps the fixes', () async {
    final h = await open();
    await say(h, [TranslatedSegment(speaker: 'NEW1', khmer: _heard, english: 'Wrong words')], _t1);
    h.controller.applyFix(h.controller.utterances.single.id,
        said: _fixed, meaning: 'Right words', fromEnglish: false, remember: true);
    h.controller.clearConversation();
    expect(h.controller.utterances, isEmpty);
    expect(corrections.all.single.meaning, 'Right words');
  });

  test('a clip is copied only when the line has one', () async {
    final h = await open();
    h.controller.settings.keepSound = true;
    await say(h, [TranslatedSegment(speaker: 'NEW1', khmer: _heard, english: 'Wrong words')], _t1);
    h.controller.applyFix(h.controller.utterances.single.id,
        said: _fixed, meaning: 'Right words', fromEnglish: false, remember: true);
    await settle();
    expect(corrections.all.single.clip, isNotNull);
    expect(File('${clipsDir.path}${Platform.pathSeparator}${corrections.all.single.clip}').existsSync(),
        isTrue);

    h.controller.settings.keepSound = false;
    await say(h, [TranslatedSegment(speaker: 'NEW2', khmer: _heard, english: 'Other words')], _t2,
        seed: 53);
    h.controller.applyFix(h.controller.utterances.last.id,
        said: _fixed, meaning: 'Right words', fromEnglish: false, remember: true);
    await settle();
    // The newer fix replaced the older one, and this line had no sound to copy.
    expect(corrections.all.single.clip, isNull);
  });

  test('endFix while sayAgain is still listening: the mic closes, no line, listening goes on', () async {
    final h = await open();
    await h.controller.beginFix();
    final heard = h.controller.sayAgain();
    expect(h.controller.isSayingAgain, isTrue);
    await h.controller.endFix();
    expect(await heard, isNull);
    expect(h.controller.isSayingAgain, isFalse);
    expect(h.translation.onceClips, isEmpty); // the mic closed before anything was said
    expect(h.controller.isListening, isTrue); // it was on before the Fix screen
    expect(h.controller.utterances, isEmpty);
  });

  test('a second clip arriving while the first is being worked on: no line', () async {
    final h = await open();
    h.translation.heardOnce =
        const HeardOnce(said: _fixed, meaning: 'Right words', fromEnglish: false);
    await h.controller.beginFix();
    final heard = h.controller.sayAgain();
    await micOpen(h);
    h.capture.chunkController.add(AudioChunk(samples: _voice(2, 37), startedAt: _t1));
    h.capture.chunkController.add(AudioChunk(samples: _voice(2, 53), startedAt: _t2));
    final result = await heard;

    expect(result?.meaning, 'Right words');
    expect(h.translation.onceClips, hasLength(1));
    expect(h.controller.utterances, isEmpty);
    expect(h.controller.pendingCount, 0);
  });
}