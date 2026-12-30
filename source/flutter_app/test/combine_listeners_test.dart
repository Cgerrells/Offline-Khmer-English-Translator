import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/ondevice/combine_listeners.dart';
import 'package:khmer_translator/ai/ondevice/krama_asr.dart';
import 'package:khmer_translator/ai/ondevice/nllb_translator.dart';
import 'package:khmer_translator/ai/ondevice/on_device_service.dart';
import 'package:khmer_translator/ai/ondevice/speaker_matcher.dart';
import 'package:khmer_translator/ai/ondevice/sota_asr.dart';

/// Khmer letters used as made-up tokens: \u1780 = ka, \u1781 = kha,
/// \u1782 = ga, \u1783 = nga.
const _ka = '\u1780';
const _kha = '\u1781';
const _ga = '\u1782';
const _nga = '\u1783';

/// Sota-style vocabulary: ids 0..4 are special (blank is 4), real tokens at
/// 5..8.
const _sotaTokens = [
  '<pad>', // 0
  '<s>', // 1
  '</s>', // 2
  '<unk>', // 3
  '<blank>', // 4
  _ka, // 5
  _kha, // 6
  _ga, // 7
  _nga, // 8
];

/// Krama-style vocabulary: blank is 0, 1, 2 and 4095 are special, real
/// tokens at 3..6.
const _kramaTokens = [
  '<blank>', // 0
  '<sos/eos>', // 1
  '<unk>', // 2
  _ka, // 3
  _kha, // 4
  _ga, // 5
  _nga, // 6
];

final _sotaTable = SpellingTable(_sotaTokens,
    blank: kSotaBlank, special: const {0, 1, 2, 3, 4});
final _kramaTable = SpellingTable(_kramaTokens,
    blank: kKramaBlank, special: const {0, 1, 2, 4095});

/// Builds [HeardFrames] in which frame t is almost surely ids[t].
HeardFrames framesFromIds(List<int> ids, int vocabSize) {
  final lp = Float32List(ids.length * vocabSize)
    ..fillRange(0, ids.length * vocabSize, -10);
  for (var t = 0; t < ids.length; t++) {
    lp[t * vocabSize + ids[t]] = -0.01;
  }
  return HeardFrames(lp, ids.length, vocabSize);
}

HeardFrames sotaSpelling(List<int> ids) => framesFromIds(ids, 9);
HeardFrames kramaSpelling(List<int> ids) => framesFromIds(ids, 7);

String combine({
  required String sota,
  required String krama,
  required HeardFrames sotaFrames,
  required HeardFrames kramaFrames,
}) =>
    combineHeard(
      sota: sota,
      krama: krama,
      sotaFrames: sotaFrames,
      kramaFrames: kramaFrames,
      sotaTable: _sotaTable,
      kramaTable: _kramaTable,
    );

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

  @override
  SpellingTable get spelling => _kramaTable;

  @override
  Future<Hearing> transcribe(Float32List samples) async => hearing;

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

/// Builds an engine whose Sota ASR writes [sotaText] with frames spelling
/// [sotaIds] (one-hot log-probabilities, 10.0 on the chosen id).
OnDeviceEngine makeEngine({
  required FakeEmbedder embedder,
  required KramaAsr secondEar,
  required RecordingTranslator translator,
  required List<int> sotaIds,
  double sotaLogProb = 10.0,
}) {
  final asr = SotaAsr(jsonEncode(_sotaTokens), (samples) async {
    final lp = Float32List(sotaIds.length * 9);
    for (var t = 0; t < sotaIds.length; t++) {
      for (var v = 0; v < 9; v++) {
        lp[t * 9 + v] = v == sotaIds[t] ? sotaLogProb : -5.0;
      }
    }
    return SotaFrames(lp, sotaIds.length, 9);
  });
  return OnDeviceEngine(
    asr: asr,
    translator: translator,
    matcher: SpeakerMatcher(embedder),
    secondEar: secondEar,
  );
}

void main() {
  group('cleanText', () {
    test('removes the ignored characters, keeping the letters', () {
      expect(cleanText('$_ka$_kha $_ga$_nga'), '$_ka$_kha$_ga$_nga');
      expect(cleanText('$_ka"$_kha"'), '$_ka$_kha'); // double quotes
      expect(cleanText('$_ka-$_kha\u00AB$_ga\u00BB'), '$_ka$_kha$_ga');
      expect(cleanText('\u201C$_ka\u201D'), _ka);
      expect(cleanText('$_ka$_kha$_ga$_nga.'), '$_ka$_kha$_ga$_nga');
      expect(cleanText(''), '');
    });
  });

  group('HeardFrames.keep', () {
    test('keeps a frame when the blank value is below -0.005', () {
      // 3 frames of vocab 3, blank is id 1: frame 0 blank -1 (kept),
      // frame 1 blank -0.004 (dropped even though another value is high),
      // frame 2 blank -2 (kept).
      final lp = Float32List.fromList([
        -1.0, -1.0, 5.0, // frame 0: blank -1
        9.0, -0.004, -3.0, // frame 1: blank -0.004
        -2.0, -2.0, 7.0, // frame 2: blank -2
      ]);
      final kept = HeardFrames.keep(lp, 3, 3, 1);
      expect(kept.frames, 2);
      expect(kept.logProbs, [ -1.0, -1.0, 5.0, -2.0, -2.0, 7.0 ]);
    });
  });

  group('combineHeard', () {
    test('a repeated letter needs a blank between it and the next one', () {
      String heard(List<int> sota, List<int> krama) => combine(
            sota: '$_ka$_ka',
            krama: _ka,
            sotaFrames: sotaSpelling(sota),
            kramaFrames: kramaSpelling(krama),
          );
      expect(heard([5, 4, 5], [3, 0, 3]), '$_ka$_ka');
      expect(heard([5, 5, 5], [3, 3, 3]), _ka);
    });

    test('the better piece is taken from each listener', () {
      // Really said: ka ga nga. Sota is a little wrong in the first letter and
      // sure of the last; Krama is sure of the first and a little wrong in the
      // last. Neither text is right, the combined one is.
      final sotaFrames = sotaSpelling([6, 7, 8]);
      sotaFrames.logProbs[5] = -1; // Sota: the first may well be ka
      final kramaFrames = kramaSpelling([3, 5, 4]);
      kramaFrames.logProbs[2 * 7 + 6] = -1; // Krama: the last may be nga
      final out = combine(
        sota: '$_kha$_ga$_nga',
        krama: '$_ka$_ga$_kha',
        sotaFrames: sotaFrames,
        kramaFrames: kramaFrames,
      );
      expect(out, '$_ka$_ga$_nga');
    });

    test('an empty text is returned unchanged', () {
      final f = sotaSpelling([5]);
      expect(combine(sota: '', krama: '$_ka$_kha',
          sotaFrames: f, kramaFrames: kramaSpelling([3, 4])), '$_ka$_kha');
      expect(combine(sota: '$_ka$_kha', krama: '',
          sotaFrames: sotaSpelling([5, 6]), kramaFrames: f), '$_ka$_kha');
    });

    test('identical texts come back unchanged', () {
      const text = '$_ka$_kha$_ga';
      final out = combine(
        sota: text,
        krama: text,
        sotaFrames: sotaSpelling([5, 6, 7]),
        kramaFrames: kramaSpelling([3, 4, 5]),
      );
      expect(out, text);
    });
  });

  group('service', () {
    final embedder = FakeEmbedder({
      0.2: Float32List.fromList([0, 1]),
    });

    Future<OnDeviceTranslationService> service(OnDeviceEngine engine) async {
      return OnDeviceTranslationService(() async => engine);
    }

    test('the combined text is what gets translated', () async {
      final translator = RecordingTranslator();
      // Really said: ga ka nga ga nga ka. Sota gets the third letter wrong,
      // Krama the last one (but thinks ka is possible there), so the
      // combined text is one that neither listener wrote.
      final kramaFrames = kramaSpelling([5, 3, 6, 5, 6, 4]);
      kramaFrames.logProbs[5 * 7 + 3] = -1;
      final engine = makeEngine(
        embedder: embedder,
        secondEar: FakeKrama(Hearing(
          '$_ga$_ka$_nga$_ga$_nga$_kha',
          0.95,
          parts: [HeardPart(0, '$_ga$_ka$_nga$_ga$_nga$_kha', 0.95, kramaFrames)],
        )),
        translator: translator,
        sotaIds: [7, 5, 6, 7, 8, 5],
        sotaLogProb: -0.6,
      );
      final s = await service(engine);
      final segments = await s.translate(
        chunkWav: clip(0.2),
        chunkDuration: 1,
        references: const [],
        recentContext: const [],
      );
      expect(segments, hasLength(1));
      expect(segments.single.khmer, '$_ga$_ka$_nga$_ga$_nga$_ka');
      expect(translator.khmerCalls, ['$_ga$_ka$_nga$_ga$_nga$_ka']);
    });

    test('the careful text is combined instead of the quick one', () async {
      // Both quick texts end in kha; only the careful search finds nga, which
      // the second listener's sound model likes far better.
      final engine = makeEngine(
        embedder: embedder,
        secondEar: FakeKrama(Hearing(
          '$_ga$_ka$_kha',
          0.95,
          parts: [
            HeardPart(0, '$_ga$_ka$_kha', 0.95, kramaSpelling([5, 3, 6]),
                careful: '$_ga$_ka$_nga'),
          ],
        )),
        translator: RecordingTranslator(),
        sotaIds: [7, 5, 6],
        sotaLogProb: -0.6,
      );
      final s = await service(engine);
      final segments = await s.translate(
        chunkWav: clip(0.2),
        chunkDuration: 1,
        references: const [],
        recentContext: const [],
      );
      expect(segments.single.khmer, '$_ga$_ka$_nga');
    });

    test('missing frames fall back to the old choice', () async {
      final translator = RecordingTranslator();
      // Sota is only 55% sure (log-prob -0.6), Krama is 90% sure and writes
      // the same word with an exclamation mark, which the comparison ignores.
      // Krama's part has no frames, so the combining falls back to the surer
      // listener's text.
      final krama = FakeKrama(Hearing(
        '$_ka$_kha!',
        0.9,
        parts: const [HeardPart(0, '', 0.9, null)],
      ));
      final engine = makeEngine(
        embedder: embedder,
        secondEar: krama,
        translator: translator,
        sotaIds: [5, 6],
        sotaLogProb: -0.6,
      );
      final s = await service(engine);
      final segments = await s.translate(
        chunkWav: clip(0.2),
        chunkDuration: 1,
        references: const [],
        recentContext: const [],
      );
      expect(segments.single.khmer, '$_ka$_kha!');
      expect(translator.khmerCalls, ['$_ka$_kha!']);
    });
  });

  group('parity with fuse_v2.py', () {
    const fxDir = 'C:/Users/you/khmer-ondevice-tools/fuse/fx';
    const sotaTokensPath = 'C:/Users/you/khmer-models/sota/tokens.json';
    const kramaTokensPath =
        'C:/Users/you/khmer-ondevice-tools/pc/krama_tablet/tokens.json';

    test('combineHeard matches the reference cases', () {
      final dir = Directory(fxDir);
      if (!dir.existsSync()) return; // the reference folder is not installed
      final cases = jsonDecode(
              File('$fxDir/cases.json').readAsStringSync()) as List;
      final sotaTokens =
          (jsonDecode(File(sotaTokensPath).readAsStringSync()) as List)
              .cast<String>();
      final kramaTokens =
          (jsonDecode(File(kramaTokensPath).readAsStringSync()) as List)
              .cast<String>();
      final sotaTable = SpellingTable(sotaTokens,
          blank: kSotaBlank, special: const {0, 1, 2, 3, 4});
      final kramaTable = SpellingTable(kramaTokens,
          blank: kKramaBlank, special: const {0, 1, 2, 4095});
      final watch = Stopwatch();
      var totalMs = 0;
      for (var i = 0; i < cases.length; i++) {
        final c = cases[i] as Map<String, dynamic>;
        final sotaBytes = File('$fxDir/$i.sota.f32').readAsBytesSync();
        final kramaBytes = File('$fxDir/$i.krama.f32').readAsBytesSync();
        final sotaLp = Uint8List.fromList(sotaBytes).buffer.asFloat32List();
        final kramaLp = Uint8List.fromList(kramaBytes).buffer.asFloat32List();
        final sotaFrames =
            HeardFrames(sotaLp, c['sotaFrames'] as int, sotaTokens.length);
        final kramaFrames =
            HeardFrames(kramaLp, c['kramaFrames'] as int,
                kramaTokens.length);
        watch..reset()..start();
        final out = combineHeard(
          sota: c['sota'] as String,
          krama: c['krama'] as String,
          sotaFrames: sotaFrames,
          kramaFrames: kramaFrames,
          sotaTable: sotaTable,
          kramaTable: kramaTable,
        );
        totalMs += watch.elapsedMilliseconds;
        expect(out, c['expected'] as String,
            reason: 'case $i');
      }
      // Printed in this test only: the mean time per case.
      // ignore: avoid_print
      print('combineHeard parity: ${cases.length} cases, '
          'mean ${(totalMs / cases.length).toStringAsFixed(1)} ms per case');
    });
  });
}