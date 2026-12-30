import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/ondevice/sota_asr.dart';

/// Builds a fake encoder whose argmax sequence is [ids] (one frame per id).
/// Log-probabilities are one-hot with 10.0 on the chosen id and 0.0 elsewhere.
SotaFrames framesFromIds(List<int> ids, {int vocabSize = 8}) {
  final lp = Float32List(ids.length * vocabSize);
  for (var t = 0; t < ids.length; t++) {
    lp[t * vocabSize + ids[t]] = 10.0;
  }
  return SotaFrames(lp, ids.length, vocabSize);
}

SotaEncoder fakeEncoder(SotaFrames Function(Float32List part) f) {
  return (samples) async => f(samples);
}

/// Minimal 16-bit PCM WAV with [extraBeforeData] bytes of an extra chunk
/// inserted between `fmt ` and `data`.
Uint8List buildWav({
  required int sampleRate,
  required int channels,
  required List<int> samples,
  int bitsPerSample = 16,
  int audioFormat = 1,
  Uint8List? extraBeforeData,
}) {
  final blockAlign = channels * bitsPerSample ~/ 8;
  final frameCount = samples.length ~/ channels;
  final dataSize = frameCount * blockAlign;
  final fmtSize = 16;
  final extra = extraBeforeData ?? Uint8List(0);
  final bytes = Uint8List(12 + 8 + fmtSize + 8 + extra.length + (extra.length & 1) + 8 + dataSize);
  final bd = ByteData.sublistView(bytes);
  void ascii(int o, String s) {
    for (var i = 0; i < s.length; i++) {
      bytes[o + i] = s.codeUnitAt(i);
    }
  }

  ascii(0, 'RIFF');
  bd.setUint32(4, bytes.length - 8, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  bd.setUint32(16, fmtSize, Endian.little);
  bd.setUint16(20, audioFormat, Endian.little);
  bd.setUint16(22, channels, Endian.little);
  bd.setUint32(24, sampleRate, Endian.little);
  bd.setUint32(28, sampleRate * blockAlign, Endian.little);
  bd.setUint16(32, blockAlign, Endian.little);
  bd.setUint16(34, bitsPerSample, Endian.little);
  var o = 20 + fmtSize;
  if (extra.isNotEmpty) {
    ascii(o, 'LIST');
    bd.setUint32(o + 4, extra.length, Endian.little);
    bytes.setRange(o + 8, o + 8 + extra.length, extra);
    o += 8 + extra.length + (extra.length & 1); // word-align odd chunks
  }
  ascii(o, 'data');
  bd.setUint32(o + 4, dataSize, Endian.little);
  o += 8;
  for (final s in samples) {
    bd.setInt16(o, s, Endian.little);
    o += 2;
  }
  return bytes;
}

void main() {
  const tokensJson =
      '["<unk>", "<s>", "</s>", "<pad>", "<blank>", "a", "b", "c"]';

  group('ctcGreedy', () {
    test('repeated ids collapse', () {
      // 5 5 5 -> single 5.
      final f = framesFromIds([5, 5, 5]);
      expect(ctcGreedy(f), [5]);
    });

    test('blank separates repeats', () {
      // 5 4 5 -> 5, 5 (two separate tokens).
      final f = framesFromIds([5, 4, 5]);
      expect(ctcGreedy(f), [5, 5]);
      // 5 5 4 5 5 -> 5, 5.
      final g = framesFromIds([5, 5, 4, 5, 5]);
      expect(ctcGreedy(g), [5, 5]);
    });

    test('special ids are kept in the id list but not printed by decode', () {
      final f = framesFromIds([1, 5, 2, 4, 6]);
      final ids = ctcGreedy(f);
      expect(ids, [1, 5, 2, 6]);
      final asr = SotaAsr(tokensJson, (s) async => f);
      // decode skips ids < 5: 1 (<s>), 2 (</s>) dropped; 5 -> "a", 6 -> "b".
      expect(sotaDecode(asr.vocab, ids), 'ab');
    });
  });

  group('splitAtQuiet', () {
    test('long audio splits into pieces of at most 15 s that sum to the original length', () {
      // 40 s of audio with a quiet gap at 10 s.
      final n = 40 * 16000;
      final samples = Float32List(n);
      for (var i = 0; i < n; i++) {
        samples[i] = (i % 97) / 97.0 - 0.5; // noisy everywhere
      }
      // Quiet gap 10.0 s .. 10.1 s.
      for (var i = 10 * 16000; i < 10 * 16000 + 1600; i++) {
        samples[i] = 0;
      }
      final parts = splitAtQuiet(samples);
      expect(parts.length, greaterThan(1));
      var total = 0;
      for (final p in parts) {
        expect(p.length, lessThanOrEqualTo(15 * 16000));
        total += p.length;
      }
      expect(total, n);
      // The cut lands in the quiet gap.
      expect(parts.first.length, greaterThan(8 * 16000));
      expect(parts.first.length, lessThanOrEqualTo(15 * 16000));
      expect(parts.first[parts.first.length - 800], 0.0);
    });

    test('short audio is a single piece, trailing <= 0.1 s is dropped', () {
      final samples = Float32List(16000 * 3); // 3 s
      final parts = splitAtQuiet(samples);
      expect(parts.length, 1);
      expect(parts.first.length, 16000 * 3);

      // 15.05 s: first piece cut at <= 15 s, remainder <= 0.1 s dropped.
      final long = Float32List(15 * 16000 + 800);
      final p2 = splitAtQuiet(long);
      var sum = 0;
      for (final p in p2) {
        sum += p.length;
      }
      expect(sum, lessThanOrEqualTo(long.length));
      expect(sum, greaterThan(15 * 16000 - 1600));
    });
  });

  group('SotaAsr.transcribe', () {
    test('runs the encoder per piece and joins decoded text', () async {
      final calls = <int>[];
      final asr = SotaAsr(tokensJson, (part) async {
        calls.add(part.length);
        // Emit "a" (5) then blank then "b" (6) for every piece.
        return framesFromIds([5, 4, 6]);
      });
      final samples = Float32List(16000 * 20); // 20 s -> two pieces
      final text = (await asr.transcribe(samples)).text;
      expect(text, 'abab');
      expect(calls.length, 2);
      expect(calls.reduce((a, b) => a + b), lessThanOrEqualTo(samples.length));
    });

    test('audio of 0.1 s or less gives an empty string', () async {
      var called = false;
      final asr = SotaAsr(tokensJson, (part) async {
        called = true;
        return framesFromIds([5]);
      });
      expect((await asr.transcribe(Float32List(1600))).text, '');
      expect((await asr.transcribe(Float32List(1599))).text, '');
      expect(called, isFalse);
    });
  });

  group('wavToSamples', () {
    test('handles an extra chunk before data', () {
      final wav = buildWav(
        sampleRate: 16000,
        channels: 1,
        samples: [0, 16384, -16384, -32768, 32767],
        extraBeforeData: Uint8List.fromList([1, 2, 3, 4, 5]),
      );
      final out = wavToSamples(wav);
      expect(out.length, 5);
      expect(out[0], closeTo(0.0, 1e-6));
      expect(out[1], closeTo(0.5, 1e-6));
      expect(out[2], closeTo(-0.5, 1e-6));
      expect(out[3], closeTo(-1.0, 1e-6));
      expect(out[4], closeTo(32767 / 32768.0, 1e-6));
    });

    test('stereo is downmixed to mono', () {
      final wav = buildWav(
        sampleRate: 16000,
        channels: 2,
        samples: [16384, -16384, 32767, 32767],
      );
      final out = wavToSamples(wav);
      expect(out.length, 2);
      expect(out[0], closeTo(0.0, 1e-6));
      expect(out[1], closeTo(32767 / 32768.0, 1e-6));
    });

    test('rejects 8 kHz', () {
      final wav = buildWav(sampleRate: 8000, channels: 1, samples: [1, 2, 3]);
      expect(() => wavToSamples(wav), throwsFormatException);
    });

    test('rejects non-WAV and non-16-bit', () {
      expect(() => wavToSamples(Uint8List.fromList([1, 2, 3])),
          throwsFormatException);
      final wav = buildWav(
        sampleRate: 16000,
        channels: 1,
        samples: [1, 2, 3],
        bitsPerSample: 32,
      );
      expect(() => wavToSamples(wav), throwsFormatException);
    });
  });

  group('noise', () {
    /// Frames whose chosen id has probability [p].
    SotaFrames sure(List<int> ids, double p) {
      final f = framesFromIds(ids);
      for (var i = 0; i < f.logProbs.length; i++) {
        f.logProbs[i] = math.log(f.logProbs[i] > 0 ? p : (1 - p) / 20);
      }
      return f;
    }

    test('confidence is the mean of each token at its surest', () {
      expect(ctcConfidence(sure([4, 5, 4, 6], 0.3)), closeTo(0.3, 1e-6));
      expect(ctcConfidence(sure([4, 4], 0.3)), 1); // wrote nothing
      final f = sure([5, 5, 6], 0.2);
      f.logProbs[f.vocabSize + 5] = math.log(0.8); // the second frame of the first token
      expect(ctcConfidence(f), closeTo(0.5, 1e-6));
    });

    Future<Hearing> hear(SotaFrames f) =>
        SotaAsr('["","","","","","ក","."]', (_) async => f).transcribe(Float32List(16000));

    test('unsure text and lone punctuation are noise, sure text is not', () async {
      expect((await hear(sure([5], 0.31))).isNoise, isTrue);
      expect((await hear(sure([5], 0.47))).isNoise, isFalse);
      expect((await hear(sure([6], 0.9))).isNoise, isTrue);
      expect((await hear(sure([4], 0.9))).isNoise, isFalse); // wrote nothing
    });

    test('surely Khmer needs mostly Khmer letters and a sure model', () {
      expect(const Hearing('កខ a', 0.65).isSurelyKhmer, isTrue);
      expect(const Hearing('កខ a', 0.6).isSurelyKhmer, isFalse);
      expect(const Hearing('ក abc', 0.9).isSurelyKhmer, isFalse);
      expect(Hearing.nothing.isSurelyKhmer, isFalse);
    });

    test('isLatin needs at least one A-Z letter and no Khmer letter', () {
      expect(const Hearing('hello', 0.5).isLatin, isTrue);
      expect(const Hearing('hello កខ', 0.5).isLatin, isFalse);
      expect(const Hearing('123!', 0.5).isLatin, isFalse); // no letters
      expect(Hearing.nothing.isLatin, isFalse);
      expect(const Hearing('...', 0.5).isLatin, isFalse);
    });
  });
}
