import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/translation_types.dart';
import 'package:khmer_translator/ai/ondevice/english_listener.dart';
import 'package:khmer_translator/ai/ondevice/fix_helper.dart';
import 'package:khmer_translator/ai/ondevice/krama_asr.dart';
import 'package:khmer_translator/ai/ondevice/nllb_translator.dart';
import 'package:khmer_translator/ai/ondevice/on_device_service.dart';
import 'package:khmer_translator/ai/ondevice/speaker_matcher.dart';
import 'package:khmer_translator/ai/ondevice/sota_asr.dart';
import 'package:khmer_translator/ai/ondevice/voice_detector.dart';

// The hello and I sentences, as \u escapes.
const _khmerHello = '\u179F\u17BD\u179F\u178F\u17B8';
const _khmerI = '\u1781\u17D9\u1789\u17BB\u17C6';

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

/// Embedder that maps the first sample of a clip to a fixed vector.
class FakeEmbedder implements VoiceEmbedder {
  FakeEmbedder(this.voices);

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

/// Embedder that counts calls and forwards to another embedder.
class CountingEmbedder implements VoiceEmbedder {
  CountingEmbedder(this.inner, this.calls);

  final VoiceEmbedder inner;
  final List<int> calls;

  @override
  Future<Float32List> embed(Float32List samples) async {
    calls.add(samples.length);
    return inner.embed(samples);
  }
}

/// Khmer ASR that always returns [hearing].
class FixedAsr implements SotaAsr {
  FixedAsr(this.hearing);

  final Hearing hearing;

  @override
  Future<Hearing> transcribe(Float32List samples) async => hearing;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}

/// Fake English listener: [english] decides isEnglish, [transcript] the text.
class FakeEnglishListener implements EnglishListener {
  FakeEnglishListener({this.english = true, this.transcript = 'hello world'});

  final bool english;
  final String transcript;

  @override
  Future<bool> isEnglish(Float32List samples) async => english;

  @override
  Future<String> transcribe(Float32List samples) async => transcript;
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
    return _khmerHello;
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

/// Second Khmer listener that always returns [hearing].
class FakeSecond extends KramaAsr {
  FakeSecond(this.hearing)
      : super('["a","b"]', (_) async => (ids: <int>[], probs: <double>[], heard: null, careful: null));

  final Hearing hearing;

  @override
  Future<Hearing> transcribe(Float32List samples) async => hearing;
}

/// Voice detector that takes a clip for a voice when a quarter of it is loud.
class LoudVoiceDetector implements VoiceDetector {
  @override
  bool hasVoice(Float32List samples) =>
      samples.where((v) => v > 0.1).length * 4 > samples.length;
}

/// Voice detector that always says the clip is noise.
class NoVoiceDetector implements VoiceDetector {
  @override
  bool hasVoice(Float32List samples) => false;
}

void main() {
  final embedder = FakeEmbedder({
    0.5: Float32List.fromList([1, 0]),
    0.2: Float32List.fromList([0, 1]),
  });

  OnDeviceEngine engine({
    Hearing khmer = const Hearing(_khmerHello, 0.8),
    EnglishListener? english,
    RecordingTranslator? translator,
    KramaAsr? secondEar,
    VoiceDetector? voice,
    VoiceEmbedder? embed,
  }) {
    return OnDeviceEngine(
      asr: FixedAsr(khmer),
      translator: translator ?? RecordingTranslator(),
      matcher: SpeakerMatcher(embed ?? embedder),
      english: english,
      secondEar: secondEar,
      voice: voice,
    );
  }

  Future<OnDeviceTranslationService> service(
    OnDeviceEngine e, {
    FixLookup? fixFor,
    int failFirstLoads = 0,
  }) async {
    var loads = 0;
    return OnDeviceTranslationService(() async {
      loads++;
      if (loads <= failFirstLoads) throw StateError('load failed');
      return e;
    }, fixFor: fixFor);
  }

  Future<List<TranslatedSegment>> translate(OnDeviceTranslationService s) =>
      s.translate(
        chunkWav: clip(0.2),
        chunkDuration: 1,
        references: const [],
        recentContext: const [],
      );

  test('a fix is used in both directions and the translator is not called',
      () async {
    final translator = RecordingTranslator();
    String? fix(String said, {required bool fromEnglish}) =>
        fromEnglish ? 'FIXED KHMER' : 'FIXED ENGLISH';
    // Khmer speech: the fix replaces the English translation.
    final khmer = await service(engine(translator: translator), fixFor: fix);
    final khmerSegments = await translate(khmer);
    expect(khmerSegments.single.english, 'FIXED ENGLISH');
    expect(khmerSegments.single.khmer, _khmerHello);
    expect(translator.toEnglishCalls, 0);

    // English speech: the fix replaces the Khmer translation.
    final english = await service(
      engine(
        translator: translator,
        english: FakeEnglishListener(),
        khmer: const Hearing('hello', 0.55),
      ),
      fixFor: fix,
    );
    final englishSegments = await translate(english);
    expect(englishSegments.single.fromEnglish, isTrue);
    expect(englishSegments.single.khmer, 'FIXED KHMER');
    expect(translator.toKhmerCalls, 0);
  });

  test('another sentence is translated as normal', () async {
    final translator = RecordingTranslator();
    // A fix exists for the hello sentence; the clip says the I sentence,
    // so no fix applies.
    final s = await service(
      engine(
        translator: translator,
        khmer: const Hearing(_khmerI, 0.8),
      ),
      fixFor: (said, {required bool fromEnglish}) =>
          said == _khmerHello ? 'FIXED' : null,
    );
    final segments = await translate(s);
    expect(segments.single.khmer, _khmerI);
    expect(segments.single.english, 'hello world');
    expect(translator.toEnglishCalls, 1);
  });

  test('a throwing fixFor still translates', () async {
    final translator = RecordingTranslator();
    final s = await service(
      engine(translator: translator),
      fixFor: (said, {required bool fromEnglish}) =>
          throw StateError('store failed'),
    );
    final segments = await translate(s);
    expect(segments.single.english, 'hello world');
    expect(translator.toEnglishCalls, 1);
  });

  test('an unclear clip stays unclear even with fixes', () async {
    final translator = RecordingTranslator();
    final s = await service(
      engine(
        translator: translator,
        // The two listeners disagree far above the unclear threshold.
        secondEar: FakeSecond(const Hearing(_khmerI, 0.1)),
      ),
      fixFor: (said, {required bool fromEnglish}) => 'FIXED',
    );
    final segments = await translate(s);
    expect(segments.single.khmer, '');
    expect(segments.single.english, '');
    expect(translator.toEnglishCalls, 0);
  });

  test('listenOnce hears Khmer and gives the translation', () async {
    final s = await service(engine());
    final heard = await s.listenOnce(clip(0.2));
    expect(heard, isNotNull);
    expect(heard!.said, _khmerHello);
    expect(heard.meaning, 'hello world');
    expect(heard.fromEnglish, isFalse);
  });

  test('listenOnce hears English and gives the Khmer translation', () async {
    final s = await service(
      engine(
        khmer: const Hearing('hello', 0.55),
        english: FakeEnglishListener(transcript: 'hello world'),
      ),
    );
    final heard = await s.listenOnce(clip(0.2));
    expect(heard, isNotNull);
    expect(heard!.said, 'hello world');
    expect(heard.meaning, _khmerHello);
    expect(heard.fromEnglish, isTrue);
  });

  test('listenOnce gives null for silence', () async {
    final s = await service(engine(voice: NoVoiceDetector()));
    expect(await s.listenOnce(clip(0.0)), isNull);
  });

  test('listenOnce calls the embedder zero times and the next translate '
      'still gives the first new voice NEW1', () async {
    final calls = <int>[];
    final s = await service(engine(embed: CountingEmbedder(embedder, calls)));
    await s.listenOnce(clip(0.2));
    expect(calls, isEmpty);
    final segments = await translate(s);
    expect(segments.single.speaker, 'NEW1');
  });

  test('translateText works in both directions', () async {
    final translator = RecordingTranslator();
    final s = await service(engine(translator: translator));
    expect(await s.translateText(_khmerHello, fromEnglish: false),
        'hello world');
    expect(translator.toEnglishCalls, 1);
    expect(await s.translateText('hello world', fromEnglish: true),
        _khmerHello);
    expect(translator.toKhmerCalls, 1);
  });

  test('after an error the next call works', () async {
    final s = await service(engine(), failFirstLoads: 1);
    await expectLater(translate(s), throwsStateError);
    final segments = await translate(s);
    expect(segments.single.english, 'hello world');
  });
}