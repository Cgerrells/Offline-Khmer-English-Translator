import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/audio/audio_chunk.dart';
import 'package:khmer_translator/audio/pcm16_decoder.dart';
import 'package:khmer_translator/audio/wav.dart';

void main() {
  group('encodeWav', () {
    test('header bytes and little-endian samples', () {
      final wav = encodeWav(Int16List.fromList([0, 1, -1, 0x1234, -32768, 32767]));
      expect(wav.length, 44 + 12);
      expect(wav.sublist(0, 44), [
        0x52, 0x49, 0x46, 0x46, // RIFF
        48, 0, 0, 0, // 36 + 12
        0x57, 0x41, 0x56, 0x45, // WAVE
        0x66, 0x6d, 0x74, 0x20, // "fmt "
        16, 0, 0, 0, // fmt size
        1, 0, // PCM
        1, 0, // mono
        0x80, 0x3e, 0, 0, // 16000
        0x00, 0x7d, 0, 0, // byte rate 32000
        2, 0, // block align
        16, 0, // bits
        0x64, 0x61, 0x74, 0x61, // data
        12, 0, 0, 0,
      ]);
      expect(wav.sublist(44), [0, 0, 1, 0, 0xff, 0xff, 0x34, 0x12, 0x00, 0x80, 0xff, 0x7f]);
    });

    test('other sample rate and empty input', () {
      final wav = encodeWav(Int16List(0), sampleRate: 8000);
      expect(wav.length, 44);
      final bd = ByteData.sublistView(wav);
      expect(bd.getUint32(4, Endian.little), 36);
      expect(bd.getUint32(24, Endian.little), 8000);
      expect(bd.getUint32(28, Endian.little), 16000);
      expect(bd.getUint32(40, Endian.little), 0);
    });
  });

  group('AudioChunk', () {
    final samples = Int16List.fromList(List.generate(16000, (i) => i % 1000));
    final chunk = AudioChunk(samples: samples, startedAt: DateTime(2026));

    test('duration and toWav', () {
      expect(chunk.duration, 1.0);
      expect(chunk.toWav(), encodeWav(samples));
    });

    test('slice is clamped and tolerates bad input', () {
      expect(chunk.slice(0.25, 0.5), samples.sublist(4000, 8000));
      expect(chunk.slice(-3, 0.001).length, 16);
      expect(chunk.slice(0.9, 99).length, 1600);
      expect(chunk.slice(0.6, 0.4), isEmpty);
      expect(chunk.slice(double.nan, double.infinity).length, 16000);
      expect(AudioChunk(samples: Int16List(0), startedAt: DateTime(2026)).slice(0, 1), isEmpty);
    });
  });

  group('Pcm16Decoder', () {
    test('odd-length byte chunks are re-aligned', () {
      final src = Int16List.fromList([1, -2, 300, -32768, 32767, 0x1234, -5]);
      final bytes = encodeWav(src).sublist(44); // little-endian PCM
      final d = Pcm16Decoder();
      final out = <int>[];
      for (final piece in [
        bytes.sublist(0, 3),
        bytes.sublist(3, 4),
        bytes.sublist(4, 9),
        bytes.sublist(9, 9),
        bytes.sublist(9),
      ]) {
        out.addAll(d.convert(Uint8List.fromList(piece)));
      }
      expect(out, src);
    });

    test('stereo is downmixed and other rates resampled to 16 kHz', () {
      final d = Pcm16Decoder()..configure(sampleRate: 16000, channels: 2);
      final st = ByteData(8)
        ..setInt16(0, 100, Endian.little)
        ..setInt16(2, 300, Endian.little)
        ..setInt16(4, -10, Endian.little)
        ..setInt16(6, -30, Endian.little);
      expect(d.convert(st.buffer.asUint8List()), [200, -20]);

      final r = Pcm16Decoder()..configure(sampleRate: 48000, channels: 1);
      final input = Int16List.fromList(List.generate(4800, (i) => 1000));
      var n = 0;
      // 100 ms in uneven pieces → ~1600 samples out.
      final bytes = encodeWav(input).sublist(44);
      for (var o = 0; o < bytes.length; o += 999) {
        final e = (o + 999).clamp(0, bytes.length);
        final out = r.convert(Uint8List.fromList(bytes.sublist(o, e)));
        expect(out.every((v) => v == 1000), isTrue);
        n += out.length;
      }
      expect(n, closeTo(1600, 1));
    });
  });
}
