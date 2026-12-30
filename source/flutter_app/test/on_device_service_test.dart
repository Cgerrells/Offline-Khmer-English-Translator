import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/translation_types.dart';
import 'package:khmer_translator/ai/ondevice/english_listener.dart';
import 'package:khmer_translator/ai/ondevice/english_words.dart';
import 'package:khmer_translator/ai/ondevice/nllb_tokenizer.dart';
import 'package:khmer_translator/ai/ondevice/nllb_translator.dart';
import 'package:khmer_translator/ai/ondevice/language_lock.dart';
import 'package:khmer_translator/ai/ondevice/on_device_service.dart';
import 'package:khmer_translator/ai/ondevice/overlap_splitter.dart';
import 'package:khmer_translator/ai/ondevice/speaker_matcher.dart';
import 'package:khmer_translator/ai/ondevice/sota_asr.dart';
import 'package:khmer_translator/ai/ondevice/voice_detector.dart';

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

/// Fake encoder whose argmax sequence is [ids] (one frame per id).
SotaFrames framesFromIds(List<int> ids, {int vocabSize = 8}) {
  final lp = Float32List(ids.length * vocabSize);
  for (var t = 0; t < ids.length; t++) {
    lp[t * vocabSize + ids[t]] = 10.0;
  }
  return SotaFrames(lp, ids.length, vocabSize);
}

/// Fake NLLB model that emits [script] tokens after `start`.
class FakeNllbModel implements NllbModel {
  FakeNllbModel(this._script);

  final List<int> _script;
  int startCalls = 0;

  @override
  Future<NllbSession> start(List<int> inputIds) async {
    startCalls++;
    var calls = 0;
    return _FakeSession(_script, () => ++calls);
  }
}

class _FakeSession implements NllbSession {
  _FakeSession(this._script, this._calls);

  final List<int> _script;
  final int Function() _calls;

  @override
  Future<int> nextToken(List<int> decoderIds) async =>
      _script[_calls() - 1];

  @override
  Future<void> close() async {}
}

/// Translator whose model call always throws.
class ThrowingTranslator extends NllbTranslator {
  ThrowingTranslator() : super(NllbTokenizer.fromJson(_tokenizerJson), _ThrowingModel());
}

class _ThrowingModel implements NllbModel {
  @override
  Future<NllbSession> start(List<int> inputIds) async => throw StateError('nllb failed');
}

/// Fake English listener: [english] decides isEnglish, [transcript] the text.
class FakeEnglishListener implements EnglishListener {
  FakeEnglishListener({this.english = true, this.transcript = 'hello world'});

  final bool english;
  final String transcript;
  int langCalls = 0;
  int transcribeCalls = 0;

  @override
  Future<bool> isEnglish(Float32List samples) async {
    langCalls++;
    return english;
  }

  @override
  Future<String> transcribe(Float32List samples) async {
    transcribeCalls++;
    return transcript;
  }
}

/// Fake English listener whose detection throws.
class ThrowingEnglishListener implements EnglishListener {
  int langCalls = 0;

  @override
  Future<bool> isEnglish(Float32List samples) async {
    langCalls++;
    throw StateError('whisper failed');
  }

  @override
  Future<String> transcribe(Float32List samples) async => 'never';
}

/// Khmer ASR that counts calls and transcribes to 'សួស្តី', by default not sure
/// enough to skip the language detector.
class CountingAsr implements SotaAsr {
  CountingAsr([this.hearing = const Hearing('សួស្តី', 0.55)]);

  final Hearing hearing;
  int calls = 0;

  @override
  Future<Hearing> transcribe(Float32List samples) async {
    calls++;
    return hearing;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}

/// Khmer ASR whose transcribe always throws.
class ThrowingAsr implements SotaAsr {
  int calls = 0;

  @override
  Future<Hearing> transcribe(Float32List samples) async {
    calls++;
    throw StateError('sota failed');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}

/// Embedder that counts calls and forwards to another embedder.
class _CountingEmbedder implements VoiceEmbedder {
  _CountingEmbedder(this.inner, this.calls);

  final VoiceEmbedder inner;
  final List<int> calls;

  @override
  Future<Float32List> embed(Float32List samples) async {
    calls.add(samples.length);
    return inner.embed(samples);
  }
}

/// Embedder whose first [failFirst] calls throw, then forwards.
class _FlakyEmbedder implements VoiceEmbedder {
  _FlakyEmbedder(this.inner, this.failFirst);

  final VoiceEmbedder inner;
  int failFirst;
  int calls = 0;

  @override
  Future<Float32List> embed(Float32List samples) async {
    calls++;
    if (calls <= failFirst) throw StateError('embed failed');
    return inner.embed(samples);
  }
}

/// Voice detector that takes a clip for a voice when a quarter of it is loud.
class LoudVoiceDetector implements VoiceDetector {
  @override
  bool hasVoice(Float32List samples) =>
      samples.where((v) => v > 0.1).length * 4 > samples.length;
}

/// Voice detector that always says the clip is noise.
class NoVoiceDetector implements VoiceDetector {
  int calls = 0;

  @override
  bool hasVoice(Float32List samples) {
    calls++;
    return false;
  }
}

/// Voice detector whose hasVoice always throws.
class ThrowingVoiceDetector implements VoiceDetector {
  int calls = 0;

  @override
  bool hasVoice(Float32List samples) {
    calls++;
    throw StateError('vad failed');
  }
}

/// NLLB translator that records which direction was used.
class RecordingTranslator implements NllbTranslator {
  int toKhmerCalls = 0;
  int toEnglishCalls = 0;

  @override
  Future<String> translateToKhmer(String english,
      {void Function(String soFar)? onPartial,
      bool Function()? isCancelled}) async {
    toKhmerCalls++;
    return 'សួស្តី';
  }

  @override
  Future<String> translate(String khmer,
          {void Function(String soFar)? onPartial,
          bool Function()? isCancelled}) async {
    toEnglishCalls++;
    return 'hello world';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}

/// Builds an engine with an English listener; the ASR transcribes to
/// 'សួស្តី' and the translator (English -> Khmer) to 'hello world'.
OnDeviceEngine makeEnglishEngine({
  required FakeEmbedder embedder,
  required EnglishListener english,
  List<int>? ids,
  NllbModel? model,
}) {
  final asr = SotaAsr(
    '["▁","▁","▁","▁","▁","សួ","ស្តី"]',
    (samples) async {
      // 55% sure: the language detector decides.
      final frames = framesFromIds(ids ?? [5, 6]);
      for (var i = 0; i < frames.logProbs.length; i++) {
        frames.logProbs[i] = frames.logProbs[i] > 0 ? -0.6 : -5;
      }
      return frames;
    },
  );
  final translator = NllbTranslator(
    NllbTokenizer.fromJson(_tokenizerJson),
    model ?? FakeNllbModel([4, 5, NllbTokenizer.eosId]),
  );
  return OnDeviceEngine(
    asr: asr,
    translator: translator,
    matcher: SpeakerMatcher(embedder),
    english: english,
  );
}

/// Embedder that maps the first sample of a clip to a fixed vector, so tests
/// control similarity exactly.
/// Hears one voice in mostly quiet sound and another in mostly loud sound.
class LoudnessEmbedder implements VoiceEmbedder {
  @override
  Future<Float32List> embed(Float32List samples) async {
    final mean = samples.fold<double>(0, (sum, v) => sum + v.abs()) / samples.length;
    return Float32List.fromList(mean < 0.18 ? [1, 0] : [0, 1]);
  }
}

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
        bestDist = d;
        best = k;
      }
    }
    if (best != null && bestDist < 0.01) return voices[best]!;
    return Float32List.fromList([key, 0]);
  }
}

const _tokenizerJson = '''
{"model":{"vocab":{"▁hello":4,"▁world":5,"▁goodbye":6,"▁":7,"h":8,"e":9,"l":10,"o":11,"w":12,"r":13,"d":14,"g":15,"b":16,"y":17},"merges":[]}}
''';

/// Builds an engine whose ASR transcribes to 'សួស្តី' (vocab tokens
/// "សួ" + "ស្តី") and whose translation is "hello world".
OnDeviceEngine makeEngine({required FakeEmbedder embedder, List<int>? ids}) {
  // Ids below kSotaNSpecial (5) are special and never printed, so the real
  // tokens live at indices 5 and 6.
  final asr = SotaAsr(
    '["▁","▁","▁","▁","▁","សួ","ស្តី"]',
    (samples) async => framesFromIds(ids ?? [5, 6]),
  );
  final tokenizer = NllbTokenizer.fromJson(_tokenizerJson);
  final translator = NllbTranslator(
    tokenizer,
    FakeNllbModel([4, 5, NllbTokenizer.eosId]),
  );
  final matcher = SpeakerMatcher(embedder);
  return OnDeviceEngine(asr: asr, translator: translator, matcher: matcher);
}

/// ASR that records the samples it heard.
class RecordingAsr implements SotaAsr {
  final List<Float32List> heard = [];

  @override
  Future<Hearing> transcribe(Float32List samples) async {
    heard.add(Float32List.fromList(samples));
    return const Hearing('សួស្តី', 0.55);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}

/// Overlap splitter with fixed tracks, or one that throws.
class FakeOverlap extends OverlapSplitter {
  FakeOverlap(this._tracks, {this.throws = false})
      : super(whoTalks: (_) async => Float32List(0), separate: (_) async => []);

  final List<Float32List>? _tracks;
  final bool throws;

  @override
  Future<List<Float32List>?> tracks(Float32List x) async {
    if (throws) throw StateError('overlap failed');
    return _tracks;
  }
}

void main() {
  // Voices: reference S1 = 0.5, unknown A = 0.2, unknown B = -0.3.
  final embedder = FakeEmbedder({
    0.5: Float32List.fromList([1, 0]),
    0.2: Float32List.fromList([0, 1]),
    -0.3: Float32List.fromList([0.7, -0.7]),
  });

  Future<OnDeviceTranslationService> service({
    OnDeviceEngine? engine,
    int failFirstLoads = 0,
    List<int>? loadCalls,
  }) async {
    loadCalls ??= <int>[];
    var loads = 0;
    return OnDeviceTranslationService(() async {
      loads++;
      loadCalls!.add(loads);
      if (loads <= failFirstLoads) throw StateError('load failed');
      return engine ?? makeEngine(embedder: embedder);
    });
  }

  test('known speaker gets the reference label', () async {
    final s = await service();
    final segments = await s.translate(
      chunkWav: clip(0.5),
      chunkDuration: 1,
      references: [
        SpeakerReference(label: 'S1', wav: clip(0.5)),
      ],
      recentContext: const [],
    );
    expect(segments, hasLength(1));
    expect(segments.single.speaker, 'S1');
    expect(segments.single.khmer, 'សួស្តី');
    expect(segments.single.english, 'hello world');
  });

  test('same unknown voice twice keeps the same NEW label', () async {
    final s = await service();
    final first = await s.translate(
      chunkWav: clip(0.2),
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    final second = await s.translate(
      chunkWav: clip(0.2),
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(first.single.speaker, 'NEW1');
    expect(second.single.speaker, 'NEW1');
  });

  test('two different unknown voices get different NEW labels', () async {
    final s = await service();
    final first = await s.translate(
      chunkWav: clip(0.2),
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    final second = await s.translate(
      chunkWav: clip(-0.3),
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(first.single.speaker, 'NEW1');
    expect(second.single.speaker, 'NEW2');
  });

  test('blank transcription gives no line', () async {
    // Encoder with only blank frames decodes to "".
    final engine = makeEngine(embedder: embedder, ids: [4, 4, 4]);
    final s = await service(engine: engine);
    final segments = await s.translate(
      chunkWav: clip(0.2),
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(segments, isEmpty);
  });

  Future<List<TranslatedSegment>> hear(Hearing khmer, FakeEnglishListener english,
      {SpokenLanguage? only}) async {
    final s = await service(
      engine: OnDeviceEngine(
        asr: CountingAsr(khmer),
        translator: RecordingTranslator(),
        matcher: SpeakerMatcher(embedder),
        english: english,
      ),
    );
    s.onlyLanguage = only;
    return s.translate(
      chunkWav: clip(0.2),
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
  }

  test('sure Khmer is kept even when the detector would say English', () async {
    final listener = FakeEnglishListener();
    final segments = await hear(const Hearing('សួស្តី', 0.8), listener);
    expect(listener.langCalls, 0);
    expect(segments.single.fromEnglish, isFalse);
    expect(segments.single.khmer, 'សួស្តី');
  });

  group('a chosen language', () {
    test('English: the detector is not asked', () async {
      final listener = FakeEnglishListener(english: false);
      final segments = await hear(const Hearing('សួស្តី', 0.45), listener,
          only: SpokenLanguage.english);
      expect(listener.langCalls, 0);
      expect(segments.single.fromEnglish, isTrue);
    });

    test('English: no words make an unclear line, never Khmer', () async {
      final segments = await hear(
          const Hearing('សួស្តី', 0.45), FakeEnglishListener(transcript: ''),
          only: SpokenLanguage.english);
      expect(segments.single.khmer, '');
      expect(segments.single.english, '');
    });

    test('English: clear Khmer is still taken as Khmer', () async {
      final segments = await hear(
          const Hearing('សួស្តី', 0.8), FakeEnglishListener(english: false),
          only: SpokenLanguage.english);
      expect(segments.single.fromEnglish, isFalse);
      expect(segments.single.khmer, 'សួស្តី');
    });

    test('Khmer: unsure Khmer is not taken as English', () async {
      final listener = FakeEnglishListener();
      final segments = await hear(const Hearing('សួស្តី', 0.45), listener,
          only: SpokenLanguage.khmer);
      expect(listener.transcribeCalls, 0);
      expect(segments.single.fromEnglish, isFalse);
    });
  });

  test('English fillers written for noise give no line', () async {
    Future<int> lines(String english, double sure) async =>
        (await hear(Hearing('W o', sure), FakeEnglishListener(transcript: english))).length;
    for (final filler in ['M', 'U', 'Mhm,', 'Mm-hmm.', 'Hmm', 'Uh, um.']) {
      expect(await lines(filler, 0.9), 0, reason: filler);
    }
    expect(await lines('This', 0.13), 0);
    for (final reply in ['Yes.', 'No', 'Okay', 'Thank you', 'Hum', '5 o']) {
      expect(await lines(reply, 0.28), 1, reason: reply);
    }
    expect(await lines('Where are you going?', 0.13), 1);
  });

  test('made-up English gives an untranslated segment and never translates',
      () async {
    final translator = RecordingTranslator();
    final s = await service(
      engine: OnDeviceEngine(
        asr: CountingAsr(const Hearing('W o', 0.13)),
        translator: translator,
        matcher: SpeakerMatcher(embedder),
        english: FakeEnglishListener(transcript: 'We have a muuck'),
        englishWords: EnglishWords('we\nhave\na\n'),
      ),
    );
    final segments = await s.translate(
      chunkWav: clip(0.2),
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(segments, hasLength(1));
    expect(segments.single.khmer, '');
    expect(segments.single.english, '');
    expect(translator.toKhmerCalls, 0);
  });

  test('good English still translates with the word check on', () async {
    final translator = RecordingTranslator();
    final s = await service(
      engine: OnDeviceEngine(
        asr: CountingAsr(const Hearing('W o', 0.13)),
        translator: translator,
        matcher: SpeakerMatcher(embedder),
        english: FakeEnglishListener(transcript: 'Where are you going?'),
        englishWords: EnglishWords('where\nare\nyou\ngoing\n'),
      ),
    );
    final segments = await s.translate(
      chunkWav: clip(0.2),
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(segments, hasLength(1));
    expect(segments.single.fromEnglish, isTrue);
    expect(segments.single.english, 'Where are you going?');
    expect(segments.single.khmer, 'សួស្តី');
    expect(translator.toKhmerCalls, 1);
  });

  test('noise gives no line at all', () async {
    final frames = framesFromIds([5, 6]);
    for (var i = 0; i < frames.logProbs.length; i++) {
      frames.logProbs[i] = frames.logProbs[i] > 0 ? -1.5 : -5; // 22% sure
    }
    final engine = OnDeviceEngine(
      asr: SotaAsr('["","","","","","ក","ខ"]', (_) async => frames),
      translator: makeEngine(embedder: embedder).translator,
      matcher: SpeakerMatcher(embedder),
    );
    final s = await service(engine: engine);
    expect(
      await s.translate(
        chunkWav: clip(0.2),
        chunkDuration: 1,
        references: const [],
        recentContext: const [],
      ),
      isEmpty,
    );
  });

  test('translator throwing keeps the Khmer with empty English', () async {
    final engine = OnDeviceEngine(
      asr: SotaAsr(
        '["▁","▁","▁","▁","▁","សួ","ស្តី"]',
        (samples) async => framesFromIds([5, 6]),
      ),
      translator: ThrowingTranslator(),
      matcher: SpeakerMatcher(embedder),
    );
    final s = await service(engine: engine);
    final segments = await s.translate(
      chunkWav: clip(0.2),
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(segments, hasLength(1));
    expect(segments.single.khmer, 'សួស្តី');
    expect(segments.single.english, '');
  });

  test('empty ASR on a clip under 1 s gives no segment', () async {
    // Encoder with only blank frames decodes to "".
    final engine = makeEngine(embedder: embedder, ids: [4, 4, 4]);
    final s = await service(engine: engine);
    final segments = await s.translate(
      chunkWav: clip(0.2, seconds: 0.8),
      chunkDuration: 0.8,
      references: const [],
      recentContext: const [],
    );
    expect(segments, isEmpty);
  });

  test('empty ASR on a 2 s clip returns one segment with cleanVoice false',
      () async {
    // The ASR itself fails (bad encoder output): the failure stays visible.
    final engine = OnDeviceEngine(
      asr: ThrowingAsr(),
      translator: makeEngine(embedder: embedder).translator,
      matcher: SpeakerMatcher(embedder),
    );
    final s = await service(engine: engine);
    final segments = await s.translate(
      chunkWav: clip(0.2, seconds: 2),
      chunkDuration: 2,
      references: const [],
      recentContext: const [],
    );
    expect(segments, hasLength(1));
    expect(segments.single.khmer, '');
    expect(segments.single.english, '');
    expect(segments.single.cleanVoice, isFalse);
    expect(segments.single.start, 0);
    expect(segments.single.end, 2);
  });

  test('short clip reuses the previous label', () async {
    final s = await service();
    final first = await s.translate(
      chunkWav: clip(0.2),
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(first.single.speaker, 'NEW1');
    // 0.3 s clip: too short to match, keeps the previous label.
    final second = await s.translate(
      chunkWav: clip(-0.3, seconds: 0.3),
      chunkDuration: 0.3,
      references: const [],
      recentContext: const [],
    );
    expect(second.single.speaker, 'NEW1');
  });

  test('failed load is retried on the next call', () async {
    final loadCalls = <int>[];
    final s =
        await service(failFirstLoads: 1, loadCalls: loadCalls);
    await expectLater(
      s.translate(
        chunkWav: clip(0.5),
        chunkDuration: 1,
        references: const [],
        recentContext: const [],
      ),
      throwsStateError,
    );
    final segments = await s.translate(
      chunkWav: clip(0.5),
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(loadCalls, [1, 2]);
    expect(segments.single.speaker, 'NEW1');
  });

  test('identify delegates to the matcher', () async {
    final s = await service();
    final result = await s.identify(
      unknownWav: clip(0.5),
      candidates: [
        SpeakerReference(label: 'S1', wav: clip(0.5)),
      ],
    );
    expect(result.matchLabel, 'S1');
    expect(result.confidence, MatchConfidence.high);
  });

  test('English piece uses translateToKhmer and not the Khmer ASR', () async {
    final listener = FakeEnglishListener();
    final asr = CountingAsr();
    final translator = RecordingTranslator();
    final engine = OnDeviceEngine(
      asr: asr,
      translator: translator,
      matcher: SpeakerMatcher(embedder),
      english: listener,
    );
    final s = await service(engine: engine);
    final segments = await s.translate(
      chunkWav: clip(0.2),
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(listener.langCalls, 1);
    expect(listener.transcribeCalls, 1);
    expect(asr.calls, 1);
    expect(translator.toKhmerCalls, 1);
    expect(translator.toEnglishCalls, 0);
    expect(segments, hasLength(1));
    expect(segments.single.fromEnglish, isTrue);
    expect(segments.single.english, 'hello world');
    expect(segments.single.khmer, 'សួស្តី');
  });

  test('English piece with a failed Khmer translation keeps the transcript',
      () async {
    final engine = makeEnglishEngine(
      embedder: embedder,
      english: FakeEnglishListener(transcript: 'hello world'),
      model: _ThrowingModel(),
    );
    final s = await service(engine: engine);
    final segments = await s.translate(
      chunkWav: clip(0.2),
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(segments, hasLength(1));
    expect(segments.single.fromEnglish, isTrue);
    expect(segments.single.english, 'hello world');
    expect(segments.single.khmer, '');
  });

  test('listener throwing falls through to the Khmer path', () async {
    final listener = ThrowingEnglishListener();
    final asr = CountingAsr();
    final translator = RecordingTranslator();
    final engine = OnDeviceEngine(
      asr: asr,
      translator: translator,
      matcher: SpeakerMatcher(embedder),
      english: listener,
    );
    final s = await service(engine: engine);
    final segments = await s.translate(
      chunkWav: clip(0.2),
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(listener.langCalls, 1);
    expect(asr.calls, 1);
    expect(translator.toKhmerCalls, 0);
    expect(translator.toEnglishCalls, 1);
    expect(segments.single.fromEnglish, isFalse);
    expect(segments.single.khmer, 'សួស្តី');
    expect(segments.single.english, 'hello world');
  });

  test('empty transcript falls through to the Khmer path', () async {
    final listener = FakeEnglishListener(transcript: '   ');
    final asr = CountingAsr();
    final engine = OnDeviceEngine(
      asr: asr,
      translator: NllbTranslator(
        NllbTokenizer.fromJson(_tokenizerJson),
        FakeNllbModel([4, 5, NllbTokenizer.eosId]),
      ),
      matcher: SpeakerMatcher(embedder),
      english: listener,
    );
    final s = await service(engine: engine);
    final segments = await s.translate(
      chunkWav: clip(0.2),
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(listener.langCalls, 1);
    expect(listener.transcribeCalls, 1);
    expect(asr.calls, 1);
    expect(segments.single.fromEnglish, isFalse);
    expect(segments.single.khmer, 'សួស្តី');
    expect(segments.single.english, 'hello world');
  });

  test('a sound description is not shown as English speech', () async {
    for (final heard in ['[Music]', '(laughs)', ' *sighs* ', '[BLANK_AUDIO] .']) {
      final asr = CountingAsr();
      final translator = RecordingTranslator();
      final s = await service(
        engine: OnDeviceEngine(
          asr: asr,
          translator: translator,
          matcher: SpeakerMatcher(embedder),
          english: FakeEnglishListener(transcript: heard),
        ),
      );
      final segments = await s.translate(
        chunkWav: clip(0.2, seconds: 2),
        chunkDuration: 2,
        references: const [],
        recentContext: const [],
      );
      expect(asr.calls, 1, reason: heard); // the Khmer model still listens
      expect(translator.toKhmerCalls, 0, reason: heard);
      expect(segments, isEmpty, reason: heard);
    }
  });

  test('warmUp loads the models once and survives a failed load', () async {
    var loads = 0;
    final s = OnDeviceTranslationService(() async {
      loads++;
      if (loads == 1) throw StateError('missing');
      return makeEnglishEngine(embedder: embedder, english: FakeEnglishListener());
    });
    await s.warmUp();
    await s.warmUp();
    await s.warmUp();
    expect(loads, 2);
  });

  test('null listener uses the Khmer path', () async {
    final asr = CountingAsr();
    final engine = OnDeviceEngine(
      asr: asr,
      translator: NllbTranslator(
        NllbTokenizer.fromJson(_tokenizerJson),
        FakeNllbModel([4, 5, NllbTokenizer.eosId]),
      ),
      matcher: SpeakerMatcher(embedder),
    );
    final s = await service(engine: engine);
    final segments = await s.translate(
      chunkWav: clip(0.2),
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(asr.calls, 1);
    expect(segments.single.fromEnglish, isFalse);
    expect(segments.single.khmer, 'សួស្តី');
    expect(segments.single.english, 'hello world');
  });

  test('only one translate runs at a time', () async {
    // A slow encoder lets us observe overlap.
    final entered = <int>[];
    final engine = OnDeviceEngine(
      asr: SotaAsr(
        '["▁","▁","▁","▁","▁","សួ","ស្តី"]',
        (samples) async {
          entered.add(entered.length + 1);
          await Future<void>.delayed(const Duration(milliseconds: 50));
          return framesFromIds([5, 6]);
        },
      ),
      translator: NllbTranslator(
        NllbTokenizer.fromJson(_tokenizerJson),
        FakeNllbModel([4, 5, NllbTokenizer.eosId]),
      ),
      matcher: SpeakerMatcher(embedder),
    );
    final s = await service(engine: engine);
    final f1 = s.translate(
      chunkWav: clip(0.2),
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    final f2 = s.translate(
      chunkWav: clip(0.2),
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    await Future.wait([f1, f2]);
    // Encoder calls never interleave: the second translate waits for the first.
    expect(entered, [1, 2]);
  });

  group('voice detection', () {
    // A clip whose first sample is [first], padded to [seconds] long.
    Uint8List clip(double first, {double seconds = 1}) =>
        makeWav(List<double>.filled((16000 * seconds).round(), first));

    test('asr throwing keeps an empty segment for a 1 s clip', () async {
      final engine = OnDeviceEngine(
        asr: ThrowingAsr(),
        translator: makeEngine(embedder: embedder).translator,
        matcher: SpeakerMatcher(embedder),
      );
      final s = await service(engine: engine);
      final segments = await s.translate(
        chunkWav: clip(0.2),
        chunkDuration: 1,
        references: const [],
        recentContext: const [],
      );
      expect(segments, hasLength(1));
      expect(segments.single.khmer, '');
      expect(segments.single.english, '');
      expect(segments.single.cleanVoice, isFalse);
      expect(segments.single.speaker, 'NEW1');
    });

    test('a clip without voice gives no line and calls nothing', () async {
      final asr = CountingAsr();
      final translator = RecordingTranslator();
      final embedderCalls = <int>[];
      final countingEmbedder = _CountingEmbedder(embedder, embedderCalls);
      final engine = OnDeviceEngine(
        asr: asr,
        translator: translator,
        matcher: SpeakerMatcher(countingEmbedder),
        voice: NoVoiceDetector(),
      );
      final s = await service(engine: engine);
      final segments = await s.translate(
        chunkWav: clip(0.2),
        chunkDuration: 1,
        references: const [],
        recentContext: const [],
      );
      expect(segments, isEmpty);
      expect(asr.calls, 0);
      expect(translator.toKhmerCalls, 0);
      expect(translator.toEnglishCalls, 0);
      expect(embedderCalls, isEmpty); // the splitter never ran
    });

    test('a throwing detector changes nothing', () async {
      final asr = CountingAsr();
      final translator = RecordingTranslator();
      final detector = ThrowingVoiceDetector();
      final engine = OnDeviceEngine(
        asr: asr,
        translator: translator,
        matcher: SpeakerMatcher(embedder),
        voice: detector,
      );
      final s = await service(engine: engine);
      final segments = await s.translate(
        chunkWav: clip(0.2),
        chunkDuration: 1,
        references: const [],
        recentContext: const [],
      );
      expect(detector.calls, greaterThan(0));
      expect(asr.calls, 1);
      expect(segments, hasLength(1));
      expect(segments.single.khmer, 'សួស្តី');
      expect(segments.single.english, 'hello world');
    });

    test('Latin Khmer-model text is transcribed by the English listener '
        'without asking isEnglish', () async {
      final listener = FakeEnglishListener();
      final asr = CountingAsr(const Hearing('hello', 0.5));
      final translator = RecordingTranslator();
      final engine = OnDeviceEngine(
        asr: asr,
        translator: translator,
        matcher: SpeakerMatcher(embedder),
        english: listener,
      );
      final s = await service(engine: engine);
      final segments = await s.translate(
        chunkWav: clip(0.2),
        chunkDuration: 1,
        references: const [],
        recentContext: const [],
      );
      expect(listener.langCalls, 0);
      expect(listener.transcribeCalls, 1);
      expect(asr.calls, 1);
      expect(translator.toKhmerCalls, 1);
      expect(segments.single.fromEnglish, isTrue);
      expect(segments.single.english, 'hello world');
      expect(segments.single.khmer, 'សួស្តី');
    });

    test('Latin text gives no line when there is no listener', () async {
      final asr = CountingAsr(const Hearing('hello', 0.5));
      final engine = OnDeviceEngine(
        asr: asr,
        translator: RecordingTranslator(),
        matcher: SpeakerMatcher(embedder),
      );
      final s = await service(engine: engine);
      final segments = await s.translate(
        chunkWav: clip(0.2),
        chunkDuration: 1,
        references: const [],
        recentContext: const [],
      );
      expect(asr.calls, 1);
      expect(segments, isEmpty);
    });

    test('noise pieces and clips get no line and no speaker label', () async {
      // Quiet samples are noise, loud ones a voice.
      final s = await service(
        engine: OnDeviceEngine(
          asr: CountingAsr(),
          translator: RecordingTranslator(),
          matcher: SpeakerMatcher(LoudnessEmbedder()),
          voice: LoudVoiceDetector(),
        ),
      );
      Future<List<TranslatedSegment>> hear(Uint8List wav, double seconds) => s.translate(
            chunkWav: wav,
            chunkDuration: seconds,
            references: const [],
            recentContext: const [],
          );
      expect(await hear(clip(0.01, seconds: 2), 2), isEmpty);
      // One clip, 5 s of noise and then 5 s of a voice: the splitter cuts it.
      final both = await hear(
        makeWav([...List.filled(80000, 0.01), ...List.filled(80000, 0.2)]),
        10,
      );
      expect(both.single.speaker, 'NEW1');
      expect(both.single.start, closeTo(5, 0.5));
    });
  });

  group('speaker labels with running averages', () {
    // Voices are directions in degrees; the clip's sample value is degrees / 200.
    // Similarity is the cosine of the angle between two voices, so 0.50 is 60
    // degrees and the 0.40 for short clips is 66 degrees.
    double value(int degrees) => (degrees + 10) / 200;
    final embedder = FakeEmbedder({
      for (final d in [0, 50, 55, 63, 80, 90, 140])
        value(d): Float32List.fromList([math.cos(d * math.pi / 180), math.sin(d * math.pi / 180)]),
    });
    OnDeviceTranslationService service() =>
        OnDeviceTranslationService(() async => makeEngine(embedder: embedder));

    Future<TranslatedSegment> say(OnDeviceTranslationService s, Uint8List wav, double seconds) async =>
        (await s.translate(
          chunkWav: wav,
          chunkDuration: seconds,
          references: const [],
          recentContext: const [],
        ))
            .single;
    Future<String> label(OnDeviceTranslationService s, int degrees, double seconds) async =>
        (await say(s, clip(value(degrees), seconds: seconds), seconds)).speaker;

    test('a short clip needs less similarity than a long one', () async {
      final short = service();
      expect(await label(short, 0, 3), 'NEW1');
      expect(await label(short, 63, 1), 'NEW1');

      final long = service();
      expect(await label(long, 0, 3), 'NEW1');
      expect(await label(long, 63, 3), 'NEW2');
    });

    test('the most similar unknown voice wins, not the first one', () async {
      final s = service();
      expect(await label(s, 0, 3), 'NEW1');
      expect(await label(s, 80, 3), 'NEW2');
      expect(await label(s, 55, 3), 'NEW2');
    });

    test('the running average follows a voice its first clip would miss', () async {
      final s = service();
      expect(await label(s, 0, 1), 'NEW1');
      expect(await label(s, 50, 3), 'NEW1'); // the average moves to 38 degrees
      expect(await label(s, 90, 3), 'NEW1');
    });

    test('the first clip counts in the average', () async {
      final s = service();
      expect(await label(s, 0, 3), 'NEW1');
      expect(await label(s, 50, 3), 'NEW1'); // the average moves to 25 degrees only
      expect(await label(s, 90, 3), 'NEW2');
    });

    test('a clip that may hold two voices does not change the average', () async {
      final s = service();
      expect(await label(s, 0, 1), 'NEW1');
      final mixed = await say(
        s,
        makeWav([
          ...wavToSamples(clip(value(50), seconds: 1.75)),
          ...wavToSamples(clip(value(140), seconds: 1.75)),
        ]),
        3.5,
      );
      expect(mixed.speaker, 'NEW1');
      expect(mixed.cleanVoice, isFalse);
      expect(await label(s, 90, 3), 'NEW2');
    });
  });

  group('overlap splitting', () {
    OnDeviceEngine overlapEngine(OverlapSplitter? overlap, RecordingAsr asr) =>
        OnDeviceEngine(
          asr: asr,
          translator: RecordingTranslator(),
          matcher: SpeakerMatcher(embedder),
          overlap: overlap,
        );

    // A 6 s clip: the first person talks for the first 3 s (value 0.5), the
    // second for the last 3 s (value 0.2).
    Uint8List twoPersonWav() => makeWav(
        List<double>.generate(96000, (i) => i < 48000 ? 0.5 : 0.2));
    Float32List trackA() {
      final t = Float32List(96000);
      for (var i = 0; i < 48000; i++) {
        t[i] = 0.5;
      }
      return t;
    }

    Float32List trackB() {
      final t = Float32List(96000);
      for (var i = 48000; i < 96000; i++) {
        t[i] = 0.2;
      }
      return t;
    }

    Future<List<TranslatedSegment>> run(
        OnDeviceEngine engine, Uint8List wav) async {
      final s = await service(engine: engine);
      return s.translate(
        chunkWav: wav,
        chunkDuration: 6,
        references: const [],
        recentContext: const [],
      );
    }

    void expectSameSegments(
        List<TranslatedSegment> a, List<TranslatedSegment> b) {
      expect(a.length, b.length);
      for (var i = 0; i < a.length; i++) {
        expect(a[i].speaker, b[i].speaker);
        expect(a[i].start, b[i].start);
        expect(a[i].end, b[i].end);
        expect(a[i].khmer, b[i].khmer);
        expect(a[i].english, b[i].english);
        expect(a[i].cleanVoice, b[i].cleanVoice);
      }
    }

    test('no overlap: results are the same as without the overlap models',
        () async {
      final asr1 = RecordingAsr();
      final withNull = await run(overlapEngine(null, asr1), twoPersonWav());
      final asr2 = RecordingAsr();
      final withEmpty = await run(
          overlapEngine(FakeOverlap(null), asr2), twoPersonWav());
      expectSameSegments(withNull, withEmpty);
      expect(withNull, isNotEmpty);
    });

    test('two tracks: each listener hears its own track, in clip order',
        () async {
      final asr = RecordingAsr();
      final s = await service(
        engine: overlapEngine(FakeOverlap([trackA(), trackB()]), asr),
      );
      final segments = await s.translate(
        chunkWav: twoPersonWav(),
        chunkDuration: 6,
        references: [SpeakerReference(label: 'S1', wav: clip(0.5))],
        recentContext: const [],
      );
      expect(segments, hasLength(2));
      // Each listener call got that track's sound, not the mix.
      expect(asr.heard, hasLength(2));
      expect(asr.heard[0].every((v) => v < 0.01 || v > 0.49), isTrue); // only track A
      expect(asr.heard[1].every((v) => v < 0.01 || (v > 0.19 && v < 0.21)), isTrue);
      expect(asr.heard[1].any((v) => v > 0.19), isTrue); // track B's sound
      // Two segments in order of start.
      expect(segments[0].speaker, 'S1');
      expect(segments[1].speaker, 'NEW1');
      expect(segments[0].start, 0.0);
      expect(segments[0].end, closeTo(51200 / 16000, 0.001));
      expect(segments[1].start, closeTo(44800 / 16000, 0.001));
      expect(segments[1].end, 6.0);
    });

    test('two tracks of the same person are not split', () async {
      final wav = makeWav(List<double>.filled(96000, 0.5));
      final late = Float32List(96000)..fillRange(48000, 96000, 0.5);
      final plain = await run(overlapEngine(null, RecordingAsr()), wav);
      final asr = RecordingAsr();
      final joined = await run(overlapEngine(FakeOverlap([trackA(), late]), asr), wav);
      expectSameSegments(plain, joined);
      expect(joined, hasLength(1));
      expect(asr.heard.single, hasLength(96000)); // the whole clip at once
    });

    test('only pieces with separated voices are not clean', () async {
      List<bool> clean(List<TranslatedSegment> s) =>
          [for (final seg in s) seg.cleanVoice];
      final turns = await run(
          overlapEngine(FakeOverlap([trackA(), trackB()]), RecordingAsr()),
          twoPersonWav());
      final early = trackB()..fillRange(44000, 48000, 0.2);
      final atOnce = await run(
          overlapEngine(FakeOverlap([trackA(), early]), RecordingAsr()),
          twoPersonWav());
      // The second piece starts with silence, which the fake embedder takes for
      // another voice, so only the first one says something here.
      expect(clean(turns).first, isTrue);
      expect(clean(atOnce), [false, false]);
    });

    test('tracks() throwing falls back to splitting the clip', () async {
      final asr1 = RecordingAsr();
      final plain = await run(overlapEngine(null, asr1), twoPersonWav());
      final asr2 = RecordingAsr();
      final throwing = await run(
          overlapEngine(FakeOverlap(null, throws: true), asr2), twoPersonWav());
      expectSameSegments(plain, throwing);
      expect(throwing, isNotEmpty);
    });

    test('the prepared clip gives the same result as translate', () async {
      final wav = twoPersonWav();
      final asr1 = RecordingAsr();
      final s1 = await service(
        engine: overlapEngine(FakeOverlap([trackA(), trackB()]), asr1),
      );
      s1.prepare(wav);
      final prepared = await s1.translate(
        chunkWav: wav,
        chunkDuration: 6,
        references: const [],
        recentContext: const [],
      );
      final asr2 = RecordingAsr();
      final direct = await run(
          overlapEngine(FakeOverlap([trackA(), trackB()]), asr2), wav);
      expectSameSegments(prepared, direct);
      expect(prepared, isNotEmpty);
    });

    test('prepare works out the label with the slow-cores voice model', () async {
      final mainCalls = <int>[];
      final labelCalls = <int>[];
      final engine = OnDeviceEngine(
        asr: SotaAsr(
          '["▁","▁","▁","▁","▁","សួ","ស្តី"]',
          (samples) async => framesFromIds([5, 6]),
        ),
        translator: NllbTranslator(
          NllbTokenizer.fromJson(_tokenizerJson),
          FakeNllbModel([4, 5, NllbTokenizer.eosId]),
        ),
        matcher: SpeakerMatcher(_CountingEmbedder(embedder, mainCalls)),
        labelEmbedder: _CountingEmbedder(embedder, labelCalls),
      );
      final s = await service(engine: engine);
      final wav = clip(0.5);
      s.prepare(wav);
      await pumpEventQueue(); // let the prepare finish before translate
      final segments = await s.translate(
        chunkWav: wav,
        chunkDuration: 1,
        references: const [],
        recentContext: const [],
      );
      expect(segments, hasLength(1));
      expect(segments.single.speaker, 'NEW1');
      expect(labelCalls, hasLength(1));
      expect(mainCalls, isEmpty);
    });

    test('prepare embeds the voice once and translate reuses it', () async {
      final embedderCalls = <int>[];
      final countingEmbedder = _CountingEmbedder(embedder, embedderCalls);
      final engine = OnDeviceEngine(
        asr: SotaAsr(
          '["▁","▁","▁","▁","▁","សួ","ស្តី"]',
          (samples) async => framesFromIds([5, 6]),
        ),
        translator: NllbTranslator(
          NllbTokenizer.fromJson(_tokenizerJson),
          FakeNllbModel([4, 5, NllbTokenizer.eosId]),
        ),
        matcher: SpeakerMatcher(countingEmbedder),
      );
      final s = await service(engine: engine);
      final wav = clip(0.5);
      s.prepare(wav);
      await pumpEventQueue(); // let the prepare finish before translate
      final prepared = await s.translate(
        chunkWav: wav,
        chunkDuration: 1,
        references: const [],
        recentContext: const [],
      );
      expect(prepared, hasLength(1));
      expect(prepared.single.speaker, 'NEW1');
      // The prepare embedded the piece; the translate reused that embedding.
      expect(embedderCalls, hasLength(1));

      final direct = await service();
      final alone = await direct.translate(
        chunkWav: wav,
        chunkDuration: 1,
        references: const [],
        recentContext: const [],
      );
      expect(alone.single.speaker, prepared.single.speaker);
    });

    test('a failing embed during prepare still gives the label in translate',
        () async {
      final flaky = _FlakyEmbedder(embedder, 1);
      final engine = OnDeviceEngine(
        asr: SotaAsr(
          '["▁","▁","▁","▁","▁","សួ","ស្តី"]',
          (samples) async => framesFromIds([5, 6]),
        ),
        translator: NllbTranslator(
          NllbTokenizer.fromJson(_tokenizerJson),
          FakeNllbModel([4, 5, NllbTokenizer.eosId]),
        ),
        matcher: SpeakerMatcher(flaky),
      );
      final s = await service(engine: engine);
      final wav = clip(0.5);
      s.prepare(wav); // the embed here throws; the prepare keeps its results
      await pumpEventQueue(); // let the prepare finish before translate
      final segments = await s.translate(
        chunkWav: wav,
        chunkDuration: 1,
        references: const [],
        recentContext: const [],
      );
      expect(segments, hasLength(1));
      expect(segments.single.speaker, 'NEW1');
      // The prepare's failed embed and the translate's own embed.
      expect(flaky.calls, 2);
    });
  });
}
