import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/ondevice/krama_asr.dart';
import 'package:khmer_translator/ai/ondevice/nllb_translator.dart';
import 'package:khmer_translator/ai/ondevice/on_device_service.dart';
import 'package:khmer_translator/ai/ondevice/overlap_splitter.dart';
import 'package:khmer_translator/ai/ondevice/speaker_matcher.dart';
import 'package:khmer_translator/ai/ondevice/sota_asr.dart';
import 'package:khmer_translator/ai/translation_types.dart';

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

/// NLLB translator that records which texts it was asked to translate.
class RecordingTranslator implements NllbTranslator {
  final List<String> khmerCalls = [];

  @override
  Future<String> translate(String khmer,
          {void Function(String soFar)? onPartial,
          bool Function()? isCancelled}) async {
    khmerCalls.add(khmer);
    return 'hello world';
  }

  @override
  Future<String> translateToKhmer(String english,
          {void Function(String soFar)? onPartial,
          bool Function()? isCancelled}) async =>
      'never';

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}

/// 'សួស្តី' written with escapes: kha-o + ua + kha + coeng + ta + ii.
const _suosdey = '\u179F\u17B5\u179F\u17D2\u178F\u17B8';

/// 'ខ្ញុំឈឺ' (a different word) written with escapes.
const _other = '\u1781\u17D2\u1789\u17BB\u17C6\u1788\u17B0\u17BE';

/// Builds an engine whose Sota ASR transcribes to 'សួស្តី' with confidence
/// 1.0, plus the optional second listener.
OnDeviceEngine makeEngine({
  required FakeEmbedder embedder,
  KramaAsr? secondEar,
  RecordingTranslator? translator,
  double sotaLogProb = 10.0,
}) {
  // Ids below kSotaNSpecial (5) are special and never printed, so the real
  // tokens live at indices 5 and 6.
  final asr = SotaAsr(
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
    asr: asr,
    translator: translator ?? RecordingTranslator(),
    matcher: SpeakerMatcher(embedder),
    secondEar: secondEar,
  );
}

/// Overlap check that answers only when the test says so.
class WaitingOverlap extends OverlapSplitter {
  WaitingOverlap() : super(whoTalks: (_) async => Float32List(0), separate: (_) async => []);

  final answer = Completer<List<Float32List>?>();

  @override
  Future<List<Float32List>?> tracks(Float32List x) => answer.future;
}

/// Voice model that answers only when the test says so.
class WaitingEmbedder extends FakeEmbedder {
  WaitingEmbedder(super.voices);

  final go = Completer<void>();

  @override
  Future<Float32List> embed(Float32List samples) async {
    await go.future;
    return super.embed(samples);
  }
}

void main() {
  // One unknown voice: every clip maps to the same embedding.
  final embedder = FakeEmbedder({
    0.2: Float32List.fromList([0, 1]),
  });

  Future<OnDeviceTranslationService> service(OnDeviceEngine engine) async {
    return OnDeviceTranslationService(() async => engine);
  }

  group('listening while the voices are told apart', () {
    late FakeKrama krama;
    late WaitingOverlap overlap;
    late WaitingEmbedder voices;
    late Future<List<TranslatedSegment>> translated;

    Future<void> begin({bool throws = false, double sotaLogProb = 10}) async {
      krama = FakeKrama(const Hearing(_suosdey, 1.0))..throws = throws;
      overlap = WaitingOverlap();
      voices = WaitingEmbedder(embedder.voices);
      final engine =
          makeEngine(embedder: voices, secondEar: krama, sotaLogProb: sotaLogProb);
      final s = await service(OnDeviceEngine(
        asr: engine.asr,
        translator: engine.translator,
        matcher: engine.matcher,
        secondEar: krama,
        overlap: overlap,
      ));
      translated = s.translate(
        chunkWav: clip(0.2, seconds: 3.5), // long enough to compare its halves
        chunkDuration: 3.5,
        references: const [],
        recentContext: const [],
      );
      await pumpEventQueue();
      expect(krama.calls, 0); // the overlap check comes first
      overlap.answer.complete(null);
      await pumpEventQueue();
    }

    test('one voice: both have listened already, and only once', () async {
      await begin();
      expect(krama.calls, 1); // the voice model has not answered yet
      voices.go.complete();
      expect((await translated).single.khmer, _suosdey);
      expect(krama.calls, 1);
    });

    test('a failing second listener is not asked twice and the line stays', () async {
      await begin(throws: true);
      voices.go.complete();
      expect((await translated).single.khmer, _suosdey);
      expect(krama.calls, 1);
    });

    test('not surely Khmer: the second listener waits for the language check', () async {
      await begin(sotaLogProb: -0.6);
      expect(krama.calls, 0);
      voices.go.complete();
      expect((await translated).single.khmer, _suosdey);
      expect(krama.calls, 1);
    });
  });

  test('agreeing listeners translate as before', () async {
    final translator = RecordingTranslator();
    final krama = FakeKrama(const Hearing(_suosdey, 1.0));
    final s = await service(makeEngine(
      embedder: embedder,
      secondEar: krama,
      translator: translator,
    ));
    final segments = await s.translate(
      chunkWav: clip(0.2),
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(krama.calls, 1);
    expect(segments, hasLength(1));
    expect(segments.single.khmer, _suosdey);
    expect(segments.single.english, 'hello world');
    expect(translator.khmerCalls, [_suosdey]);
  });

  test('disagreeing listeners give an empty line, no translation, no new speaker',
      () async {
    final translator = RecordingTranslator();
    final krama = FakeKrama(const Hearing(_other, 1.0));
    final s = await service(makeEngine(
      embedder: embedder,
      secondEar: krama,
      translator: translator,
    ));
    final first = await s.translate(
      chunkWav: clip(0.2),
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(first, hasLength(1));
    expect(first.single.khmer, '');
    expect(first.single.english, '');
    expect(first.single.cleanVoice, isFalse);
    expect(first.single.speaker, 'NEW1');
    expect(translator.khmerCalls, isEmpty);

    // The unclear piece made no new speaker: the same voice keeps NEW1.
    final second = await s.translate(
      chunkWav: clip(0.2),
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(second.single.speaker, 'NEW1');
  });

  test('a throwing second listener carries on as before', () async {
    final translator = RecordingTranslator();
    final krama = FakeKrama(const Hearing(_suosdey, 1.0))..throws = true;
    final s = await service(makeEngine(
      embedder: embedder,
      secondEar: krama,
      translator: translator,
    ));
    final segments = await s.translate(
      chunkWav: clip(0.2),
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(krama.calls, 1);
    expect(segments.single.khmer, _suosdey);
    expect(segments.single.english, 'hello world');
    expect(translator.khmerCalls, [_suosdey]);
  });

  test('the surer listener\'s text is translated', () async {
    final translator = RecordingTranslator();
    // Sota is only 55% sure (log-prob -0.6); Krama is 90% sure and writes the
    // same word with an exclamation mark, which the comparison ignores.
    final krama = FakeKrama(Hearing('$_suosdey!', 0.9));
    final s = await service(makeEngine(
      embedder: embedder,
      secondEar: krama,
      translator: translator,
      sotaLogProb: -0.6,
    ));
    final segments = await s.translate(
      chunkWav: clip(0.2),
      chunkDuration: 1,
      references: const [],
      recentContext: const [],
    );
    expect(segments.single.khmer, '$_suosdey!');
    expect(translator.khmerCalls, ['$_suosdey!']);
  });
}