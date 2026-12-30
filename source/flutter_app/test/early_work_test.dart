import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/translation_types.dart';
import 'package:khmer_translator/ai/ondevice/english_listener.dart';
import 'package:khmer_translator/ai/ondevice/krama_asr.dart';
import 'package:khmer_translator/ai/ondevice/nllb_tokenizer.dart';
import 'package:khmer_translator/ai/ondevice/nllb_translator.dart';
import 'package:khmer_translator/ai/ondevice/on_device_service.dart';
import 'package:khmer_translator/ai/ondevice/speaker_matcher.dart';
import 'package:khmer_translator/ai/ondevice/sota_asr.dart';

/// Builds a 16-bit PCM mono 16 kHz WAV from [-1, 1] samples.
Uint8List makeWav(List<double> samples) {
  final bytes = BytesBuilder();
  final dataSize = samples.length * 2;
  void tag(String s) => bytes.add(s.codeUnits);
  void u32(int v) {
    final b = ByteData(4)..setUint32(0, v, Endian.little);
    bytes.add(b.buffer.asUint8List());
  }

  void u16(int v) {
    final b = ByteData(2)..setUint16(0, v, Endian.little);
    bytes.add(b.buffer.asUint8List());
  }

  tag('RIFF');
  u32(36 + dataSize);
  tag('WAVE');
  tag('fmt ');
  u32(16);
  u16(1); // PCM
  u16(1); // mono
  u32(16000);
  u32(32000); // byte rate
  u16(2); // block align
  u16(16); // bits per sample
  tag('data');
  u32(dataSize);
  final pcm = ByteData(samples.length * 2);
  for (var i = 0; i < samples.length; i++) {
    pcm.setInt16(i * 2, (samples[i] * 32767).round(), Endian.little);
  }
  bytes.add(pcm.buffer.asUint8List());
  return bytes.toBytes();
}

/// A clip whose first sample is [first], padded to [seconds] long.
Uint8List clip(double first, {double seconds = 1}) {
  final n = (16000 * seconds).round();
  return makeWav(List<double>.filled(n, first));
}

/// Embedder that maps the first sample of a clip to a fixed vector, so tests
/// control similarity exactly.
class FakeEmbedder implements VoiceEmbedder {
  FakeEmbedder(this.voices);

  /// Keyed by the first sample value of a clip.
  final Map<double, Float32List> voices;

  @override
  Future<Float32List> embed(Float32List samples) async {
    final key =
        wavToSamples(makeWav(List<double>.filled(16000, samples[0]))).first;
    double? best;
    var bestDist = double.infinity;
    for (final k in voices.keys) {
      final d = (k - key).abs();
      if (d < bestDist) {
        best = k;
        bestDist = d;
      }
    }
    if (best != null && bestDist < 0.01) return voices[best]!;
    return Float32List.fromList([key, 0]);
  }
}

/// Second Khmer listener with a fixed answer.
class FakeKrama implements KramaAsr {
  FakeKrama(this.hearing);

  final Hearing hearing;
  bool throws = false;
  int calls = 0;

  @override
  Future<Hearing> transcribe(Float32List samples) async {
    calls++;
    if (throws) throw StateError('krama failed');
    return hearing;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}

/// Khmer ASR whose first [failFirst] calls throw, then answers [hearing].
class FlakyAsr implements SotaAsr {
  FlakyAsr(this.hearing, this.failFirst);

  final Hearing hearing;
  int failFirst;
  int calls = 0;

  @override
  Future<Hearing> transcribe(Float32List samples) async {
    calls++;
    if (calls <= failFirst) throw StateError('asr failed');
    return hearing;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}

/// 'សួស្តី' written with escapes: kha-o + ua + kha + coeng + ta + ii.
const _suosdey = '\u179F\u17B5\u179F\u17D2\u178F\u17B8';

/// 'ខ្ញុំឈឺ' (a different word) written with escapes.
const _other = '\u1781\u17D2\u1789\u17BB\u17C6\u1788\u17B0\u17BE';

/// Builds an engine whose Sota ASR transcribes to [asrText] with confidence
/// 1.0, plus the optional second listener.
OnDeviceEngine makeEngine({
  required FakeEmbedder embedder,
  SotaAsr? asr,
  NllbTranslator? translator,
  KramaAsr? secondEar,
  EnglishListener? english,
  double sotaLogProb = 10.0,
}) {
  // Ids below kSotaNSpecial (5) are special and never printed, so the real
  // tokens live at indices 5 and 6.
  final sota = asr ??
      SotaAsr(
        '["▁","▁","▁","▁","▁","\u179F\u17B5","\u179F\u17D2\u178F\u17B8"]',
        (samples) async {
          final frames = framesFromIds([5, 6]);
          for (var i = 0; i < frames.logProbs.length; i++) {
            frames.logProbs[i] = frames.logProbs[i] > 0 ? sotaLogProb : -5;
          }
          return frames;
        },
      );
  return OnDeviceEngine(
    asr: sota,
    translator: translator ?? CountingTranslator(),
    matcher: SpeakerMatcher(embedder),
    secondEar: secondEar,
    english: english,
  );
}

/// Fake encoder whose argmax sequence is [ids] (one frame per id).
SotaFrames framesFromIds(List<int> ids, {int vocabSize = 8}) {
  final lp = Float32List(ids.length * vocabSize);
  for (var t = 0; t < ids.length; t++) {
    lp[t * vocabSize + ids[t]] = 10.0;
  }
  return SotaFrames(lp, ids.length, vocabSize);
}

/// NLLB translator that records which texts it was asked to translate and
/// decodes with a fixed token script.
class CountingTranslator implements NllbTranslator {
  final List<String> khmerCalls = [];

  /// The English texts asked for with translateToKhmer.
  final List<String> englishCalls = [];

  /// Token ids the decoder emits before end-of-sequence.
  List<int> script = [4, 5];

  /// Throws on the first [failFirst] translate calls.
  int failFirst = 0;
  int calls = 0;

  /// Set while translating: the partial callback given by the service.
  void Function(String soFar)? lastOnPartial;
  bool Function()? lastIsCancelled;

  /// When set, the first translate call waits here until [release] is called,
  /// so a test can cancel the prepare while the decoder is mid-word.
  Completer<void>? gate;

  @override
  Future<String> translate(String khmer,
      {void Function(String soFar)? onPartial,
      bool Function()? isCancelled}) async {
    calls++;
    if (calls <= failFirst) throw StateError('nllb failed');
    khmerCalls.add(khmer);
    lastOnPartial = onPartial;
    lastIsCancelled = isCancelled;
    if (gate != null) {
      final g = gate!;
      if (!g.isCompleted) await g.future; // only the first call is gated
    }
    final generated = <int>[];
    for (final id in script) {
      generated.add(id);
      if (id == NllbTokenizer.eosId) break;
      if (onPartial != null) onPartial(_decode(generated));
      if (isCancelled != null && isCancelled()) {
        throw const TranslationCancelled();
      }
    }
    return _decode(generated);
  }

  /// Lets a gated translate call continue.
  void release() => gate?.complete();

  String _decode(List<int> ids) {
    const words = {4: 'hello', 5: ' world'};
    return ids.map((id) => words[id] ?? '').join();
  }

  @override
  Future<String> translateToKhmer(String english,
      {void Function(String soFar)? onPartial,
      bool Function()? isCancelled}) async {
    englishCalls.add(english);
    if (onPartial != null) onPartial(_suosdey);
    if (gate != null) {
      final g = gate!;
      if (!g.isCompleted) await g.future; // only the first call is gated
    }
    if (isCancelled != null && isCancelled()) {
      throw const TranslationCancelled();
    }
    return _suosdey;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}

/// English listener that always hears English and writes [text].
class _FakeEnglish implements EnglishListener {
  _FakeEnglish(this.text);

  final String text;

  @override
  Future<bool> isEnglish(Float32List samples) async => true;

  @override
  Future<String> transcribe(Float32List samples) async => text;
}

void main() {
  // One unknown voice: every clip maps to the same embedding.
  final embedder = FakeEmbedder({
    0.2: Float32List.fromList([0, 1]),
  });

  Future<OnDeviceTranslationService> service(OnDeviceEngine engine) async {
    return OnDeviceTranslationService(() async => engine);
  }

  test('translate without prepare gives the Khmer line with its English',
      () async {
    final translator = CountingTranslator();
    final s = await service(makeEngine(embedder: embedder, translator: translator));
    final segments = await s.translate(
      chunkWav: clip(0.2),
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(segments, hasLength(1));
    expect(segments.single.khmer, _suosdey);
    expect(segments.single.english, 'hello world');
    expect(translator.khmerCalls, [_suosdey]);
  });

  test('the same segments come back when the clip was prepared', () async {
    final translator = CountingTranslator();
    final s = await service(makeEngine(embedder: embedder, translator: translator));
    final wav = clip(0.2);
    s.prepare(wav);
    await pumpEventQueue(); // the early work gets its turn
    final segments = await s.translate(
      chunkWav: wav,
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(segments, hasLength(1));
    expect(segments.single.khmer, _suosdey);
    expect(segments.single.english, 'hello world');
    expect(translator.khmerCalls, [_suosdey]);
  });

  test('each model is called once in total when the clip was prepared',
      () async {
    final translator = CountingTranslator();
    final krama = FakeKrama(const Hearing(_suosdey, 1.0));
    final sota = _CountingSota();
    final s = await service(makeEngine(
      embedder: embedder,
      asr: sota,
      translator: translator,
      secondEar: krama,
    ));
    final wav = clip(0.2);
    s.prepare(wav);
    await pumpEventQueue(); // the early work gets its turn
    final segments = await s.translate(
      chunkWav: wav,
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(segments, hasLength(1));
    expect(segments.single.english, 'hello world');
    // The prepare did all the work; the translate reused it.
    expect(sota.calls, 1);
    expect(krama.calls, 1);
    expect(translator.calls, 1);
  });

  test('a prepare cancelled before it runs remembers nothing', () async {
    final translator = CountingTranslator();
    final sota = _CountingSota();
    final s = await service(makeEngine(
      embedder: embedder,
      asr: sota,
      translator: translator,
    ));
    final wav = clip(0.2);
    s.prepare(wav);
    s.cancelPrepared();
    final segments = await s.translate(
      chunkWav: wav,
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(segments, hasLength(1));
    expect(segments.single.khmer, _suosdey);
    expect(segments.single.english, 'hello world');
    // The cancelled prepare never ran the models; the translate did.
    expect(sota.calls, 1);
    expect(translator.khmerCalls, [_suosdey]);
  });

  test('cancelling in the middle of the decoder stops it', () async {
    final translator = CountingTranslator()..gate = Completer<void>();
    final s = await service(makeEngine(embedder: embedder, translator: translator));
    final wav = clip(0.2);
    s.prepare(wav);
    // Let the prepare reach the decoder, then cancel between two words.
    for (var i = 0; i < 100 && translator.lastOnPartial == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(translator.lastOnPartial, isNotNull);
    expect(translator.lastIsCancelled!(), isFalse);
    s.cancelPrepared();
    expect(translator.lastIsCancelled!(), isTrue); // stops at the next word
    translator.release();
    await pumpEventQueue();
    expect(s.partialEnglish.value, '');
    final segments = await s.translate(
      chunkWav: wav,
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    // The cancelled prepare was forgotten: the translate ran again.
    expect(segments, hasLength(1));
    expect(segments.single.khmer, _suosdey);
    expect(segments.single.english, 'hello world');
    expect(translator.khmerCalls, [_suosdey, _suosdey]);
  });

  test('a different clip after a cancelled prepare gives the right result',
      () async {
    final translator = CountingTranslator();
    final s = await service(makeEngine(embedder: embedder, translator: translator));
    final first = clip(0.2);
    s.prepare(first);
    s.cancelPrepared();
    final second = clip(0.3);
    final segments = await s.translate(
      chunkWav: second,
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(segments, hasLength(1));
    expect(segments.single.khmer, _suosdey);
    expect(segments.single.english, 'hello world');
    expect(translator.khmerCalls, [_suosdey]);
  });

  test('an English clip being prepared puts Khmer partial text in partialEnglish',
      () async {
    final translator = CountingTranslator()..gate = Completer<void>();
    // The Khmer model writes only English letters, so the English path runs.
    final sota = SotaAsr(
      '["▁","▁","▁","▁","▁","Hello","there"]',
      (samples) async {
        final frames = framesFromIds([5, 6]);
        for (var i = 0; i < frames.logProbs.length; i++) {
          frames.logProbs[i] = frames.logProbs[i] > 0 ? 10.0 : -5;
        }
        return frames;
      },
    );
    final s = await service(makeEngine(
      embedder: embedder,
      asr: sota,
      translator: translator,
      english: _FakeEnglish('Hello there.'),
    ));
    s.prepare(clip(0.2));
    // Wait until the prepare reaches translateToKhmer.
    for (var i = 0; i < 100 && translator.englishCalls.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(translator.englishCalls, ['Hello there.']);
    // The Khmer written so far shows on the waiting row.
    expect(s.partialEnglish.value, _suosdey);
    translator.release();
    await pumpEventQueue();
  });

  test('people talking at once: a waiting sentence keeps its work', () async {
    final translator = CountingTranslator()..gate = Completer<void>();
    final sota = _CountingSota();
    final s = await service(makeEngine(embedder: embedder, asr: sota, translator: translator));
    final done = <String>[];
    Future<void> say(String name, Uint8List wav) async {
      final segments = await s.translate(
        chunkWav: wav,
        chunkDuration: 1,
        references: const [],
        recentContext: const [],
      );
      expect(segments.single.english, 'hello world');
      done.add(name);
    }

    final first = say('first', clip(0.1)); // busy: held in the decoder
    await pumpEventQueue();
    s.prepare(clip(0.2)); // finished sentence, waiting for its turn
    s.prepare(clip(0.3)); // someone else pauses...
    s.cancelPrepared(); // ...and goes on talking
    s.prepare(clip(0.4)); // a third person pauses
    translator.release();
    await first;
    await pumpEventQueue();
    expect(sota.calls, 3); // first, 0.2 and 0.4; never the cancelled one
    await Future.wait([say('second', clip(0.2)), say('third', clip(0.4))]);
    expect(done, ['first', 'second', 'third']);
    expect(sota.calls, 3); // nothing was done twice
    expect(translator.calls, 3);
  });

  test('a finished sentence goes before early work, and is not done twice', () async {
    final translator = CountingTranslator()..gate = Completer<void>();
    final sota = _CountingSota();
    final s = await service(makeEngine(embedder: embedder, asr: sota, translator: translator));
    Future<List<TranslatedSegment>> say(Uint8List wav) => s.translate(
        chunkWav: wav, chunkDuration: 1, references: const [], recentContext: const []);
    s.prepare(clip(0.2)); // running: held in the decoder
    await pumpEventQueue();
    s.prepare(clip(0.3));
    final sentence = say(clip(0.2)); // asked for while its work is running
    s.cancelPrepared(); // stops 0.3 only
    translator.release();
    expect((await sentence).single.english, 'hello world');
    await pumpEventQueue();
    expect(sota.calls, 1);
    expect(translator.calls, 1);
  });

  test('a listener or translator that throws once during prepare is '
      'remembered as failed and works in translate', () async {
    // The first Khmer listener throws during the prepare.
    final translator = CountingTranslator();
    final sota = FlakyAsr(const Hearing(_suosdey, 1.0), 1);
    final s = await service(makeEngine(
      embedder: embedder,
      asr: sota,
      translator: translator,
    ));
    final wav = clip(0.2);
    s.prepare(wav);
    await pumpEventQueue(); // the early work gets its turn
    final first = await s.translate(
      chunkWav: wav,
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(first.single.khmer, _suosdey);
    expect(first.single.english, 'hello world');
    expect(sota.calls, 2); // failed once, then worked
    expect(translator.khmerCalls, [_suosdey]);

    // The second listener throws during the next prepare.
    final translator2 = CountingTranslator();
    final krama = FakeKrama(const Hearing(_suosdey, 1.0))..throws = true;
    final s2 = await service(makeEngine(
      embedder: embedder,
      translator: translator2,
      secondEar: krama,
    ));
    final wav2 = clip(0.2);
    s2.prepare(wav2);
    await pumpEventQueue(); // the early work gets its turn
    final second = await s2.translate(
      chunkWav: wav2,
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(second.single.khmer, _suosdey);
    expect(second.single.english, 'hello world');
    expect(krama.calls, 2); // failed once, then worked

    // The translator throws during the next prepare.
    final translator3 = CountingTranslator()..failFirst = 1;
    final s3 = await service(makeEngine(embedder: embedder, translator: translator3));
    final wav3 = clip(0.2);
    s3.prepare(wav3);
    await pumpEventQueue(); // the early work gets its turn
    final third = await s3.translate(
      chunkWav: wav3,
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(third.single.khmer, _suosdey);
    expect(third.single.english, 'hello world');
    expect(translator3.calls, 2); // failed once, then worked
    expect(translator3.khmerCalls, [_suosdey]);
  });

  test('an unclear clip stays unclear and the translator is never called',
      () async {
    final translator = CountingTranslator();
    final krama = FakeKrama(const Hearing(_other, 1.0));
    final s = await service(makeEngine(
      embedder: embedder,
      translator: translator,
      secondEar: krama,
    ));
    final wav = clip(0.2);
    s.prepare(wav);
    await pumpEventQueue(); // the early work gets its turn
    final segments = await s.translate(
      chunkWav: wav,
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(segments, hasLength(1));
    expect(segments.single.khmer, '');
    expect(segments.single.english, '');
    expect(segments.single.cleanVoice, isFalse);
    expect(translator.khmerCalls, isEmpty);
  });

  test('partialEnglish grows, has no piece prefix, and is empty at the end',
      () async {
    final translator = CountingTranslator()
      ..script = [4, 5, NllbTokenizer.eosId];
    final s = await service(makeEngine(embedder: embedder, translator: translator));
    final seen = <String>[];
    s.partialEnglish.addListener(() => seen.add(s.partialEnglish.value));
    final segments = await s.translate(
      chunkWav: clip(0.2),
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(segments.single.english, 'hello world');
    // The partials grow with the decoded words and never carry a "(1/2)" prefix.
    expect(seen, containsAll(<String>['hello', 'hello world']));
    for (final partial in seen) {
      expect(partial, isNot(contains('(1/2)')));
      expect(partial, isNot(contains('/2)')));
    }
    // The words are cleared again when the translate finishes.
    expect(s.partialEnglish.value, '');
  });
}

/// Sota ASR that always answers 'សួស្តី' and counts its calls.
class _CountingSota implements SotaAsr {
  int calls = 0;

  @override
  Future<Hearing> transcribe(Float32List samples) async {
    calls++;
    return const Hearing(_suosdey, 1.0);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}