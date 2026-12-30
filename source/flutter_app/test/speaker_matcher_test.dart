import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/ondevice/speaker_matcher.dart';
import 'package:khmer_translator/ai/ondevice/sota_asr.dart';
import 'package:khmer_translator/ai/translation_types.dart';

/// Embedder that maps the first sample of a clip to a fixed vector, so tests
/// control similarity exactly. Counts how often it is called.
class FakeEmbedder implements VoiceEmbedder {
  FakeEmbedder(this.voices);

  /// Keyed by the first sample value of a clip.
  final Map<double, Float32List> voices;

  int embedCalls = 0;

  @override
  Future<Float32List> embed(Float32List samples) async {
    embedCalls++;
    // Key by the decoded first sample, exactly as SpeakerMatcher sees it.
    final key = wavToSamples(makeWav(List<double>.filled(16000, samples[0]))).first;
    // Snap to the nearest configured voice (PCM rounding differs by a hair).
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

void main() {
  // Voice vectors keyed by the float32-rounded first sample of each clip:
  // unknown = [1, 0]; reference voices are unit vectors with a chosen x.
  Float32List voice(double x) {
    final y = (1 - x * x) <= 0 ? 0.0 : sqrt(1 - x * x);
    return Float32List.fromList([x, y]);
  }

  final embedder = FakeEmbedder({
    for (final x in [1.0, 0.9, 0.8, 0.6, 0.5, 0.3])
      wavToSamples(clip(x)).first: voice(x),
  });

  SpeakerReference ref(String label, double first) =>
      SpeakerReference(label: label, wav: clip(first));

  group('cosineSimilarity', () {
    test('identical vectors are 1', () {
      final v = Float32List.fromList([1, 2, 3]);
      expect(cosineSimilarity(v, v), closeTo(1.0, 1e-6));
    });

    test('empty or zero vectors are 0', () {
      final v = Float32List.fromList([1, 0]);
      expect(cosineSimilarity(Float32List(0), v), 0);
      expect(cosineSimilarity(v, Float32List(0)), 0);
      expect(cosineSimilarity(Float32List(2), v), 0);
      expect(cosineSimilarity(Float32List.fromList([0, 0]), v), 0);
    });
  });

  group('SpeakerMatcher.bestMatch', () {
    test('returns the highest-scoring candidate and its score', () async {
      final matcher = SpeakerMatcher(embedder);
      final best = await matcher.bestMatch(voice(1.0), [ref('P1', 0.6), ref('P2', 0.9)]);
      expect(best, isNotNull);
      expect(best!.label, 'P2');
      expect(best.score, closeTo(0.9, 1e-6));
    });

    test('no threshold: even a low score is returned', () async {
      final matcher = SpeakerMatcher(embedder);
      final best = await matcher.bestMatch(voice(1.0), [ref('P1', 0.3)]);
      expect(best, isNotNull);
      expect(best!.label, 'P1');
      expect(best.score, closeTo(0.3, 1e-6));
    });

    test('unreadable candidates are skipped', () async {
      final matcher = SpeakerMatcher(embedder);
      final best = await matcher.bestMatch(voice(1.0), [
        SpeakerReference(label: 'P1', wav: clip(1.0, seconds: 0.2)),
        ref('P2', 0.8),
      ]);
      expect(best!.label, 'P2');
      expect(best.score, closeTo(0.8, 1e-6));
    });

    test('no candidates or no readable candidate gives null', () async {
      final matcher = SpeakerMatcher(embedder);
      expect(await matcher.bestMatch(voice(1.0), []), isNull);
      expect(
        await matcher.bestMatch(voice(1.0), [
          SpeakerReference(label: 'P1', wav: clip(1.0, seconds: 0.2)),
        ]),
        isNull,
      );
    });
  });

  group('SpeakerMatcher.identify', () {
    test('best match wins', () async {
      final matcher = SpeakerMatcher(embedder);
      final result = await matcher.identify(
        unknownWav: clip(1.0),
        candidates: [ref('P1', 0.6), ref('P2', 0.9)],
      );
      expect(result.matchLabel, 'P2');
    });

    test('below threshold matches nobody', () async {
      final matcher = SpeakerMatcher(embedder);
      final result = await matcher.identify(
        unknownWav: clip(1.0),
        candidates: [ref('P1', 0.5), ref('P2', 0.3)],
      );
      expect(result.matchLabel, isNull);
    });

    test('several clips per person counts by their best clip', () async {
      final matcher = SpeakerMatcher(embedder);
      final result = await matcher.identify(
        unknownWav: clip(1.0),
        candidates: [
          ref('P1', 0.3), // bad clip for P1
          ref('P2', 0.6), // P2's only clip
          ref('P1', 0.9), // good clip for P1 wins
        ],
      );
      expect(result.matchLabel, 'P1');
    });

    test('no references matches nobody', () async {
      final matcher = SpeakerMatcher(embedder);
      final result =
          await matcher.identify(unknownWav: clip(1.0), candidates: []);
      expect(result.matchLabel, isNull);
    });

    test('short unknown clip matches nobody', () async {
      final matcher = SpeakerMatcher(embedder);
      final result = await matcher.identify(
        unknownWav: clip(1.0, seconds: 0.3), // 0.3 s < 0.5 s
        candidates: [ref('P1', 1.0)],
      );
      expect(result.matchLabel, isNull);
    });

    test('unreadable WAV matches nobody', () async {
      final matcher = SpeakerMatcher(embedder);
      final result = await matcher.identify(
        unknownWav: Uint8List.fromList('not a wav file at all'.codeUnits),
        candidates: [ref('P1', 1.0)],
      );
      expect(result.matchLabel, isNull);
    });

    test('short reference clip is skipped', () async {
      final matcher = SpeakerMatcher(embedder);
      final result = await matcher.identify(
        unknownWav: clip(1.0),
        candidates: [
          SpeakerReference(label: 'P1', wav: clip(1.0, seconds: 0.2)),
          ref('P2', 0.9),
        ],
      );
      expect(result.matchLabel, 'P2');
    });

    test('reference embeddings are cached across calls', () async {
      final fresh = FakeEmbedder({
        for (final x in [1.0, 0.9, 0.6]) wavToSamples(clip(x)).first: voice(x),
      });
      final matcher = SpeakerMatcher(fresh);
      final candidates = [ref('P1', 0.9), ref('P2', 0.6)];

      final first = await matcher.identify(unknownWav: clip(1.0), candidates: candidates);
      final callsAfterFirst = fresh.embedCalls;
      final second = await matcher.identify(unknownWav: clip(1.0), candidates: candidates);

      expect(first.matchLabel, 'P1');
      expect(second.matchLabel, 'P1');
      // First call: 1 unknown + 2 references. Second call: only the unknown
      // is embedded again; references come from the cache.
      expect(callsAfterFirst, 3);
      expect(fresh.embedCalls, 4);
    });

    test('identical reference bytes are embedded only once', () async {
      final fresh = FakeEmbedder({
        for (final x in [1.0, 0.9]) wavToSamples(clip(x)).first: voice(x),
      });
      final matcher = SpeakerMatcher(fresh);
      final shared = clip(0.9);
      final candidates = [
        SpeakerReference(label: 'P1', wav: shared),
        // A NEW Uint8List object with the same bytes and the same label:
        // the content fingerprint matches, so it must not re-embed.
        SpeakerReference(label: 'P1', wav: Uint8List.fromList(shared)),
      ];

      await matcher.identify(unknownWav: clip(1.0), candidates: candidates);

      // 1 unknown + 1 reference: the duplicate bytes hit the cache.
      expect(fresh.embedCalls, 2);
    });

    test('changed bytes for a label re-embed and return the new voice', () async {
      final fresh = FakeEmbedder({
        for (final x in [1.0, 0.9, 0.6, 0.3])
          wavToSamples(clip(x)).first: voice(x),
      });
      final matcher = SpeakerMatcher(fresh);

      final first = await matcher.identify(
        unknownWav: clip(1.0),
        candidates: [ref('P1', 0.9), ref('P2', 0.6)],
      );
      expect(first.matchLabel, 'P1');
      expect(fresh.embedCalls, 3); // unknown + 2 references

      // Same label P1, different bytes: re-embed and replace the entry.
      final second = await matcher.identify(
        unknownWav: clip(1.0),
        candidates: [ref('P1', 0.3), ref('P2', 0.6)],
      );
      expect(second.matchLabel, 'P2'); // P1's new clip is now far away
      // Second call: unknown + P1 re-embedded; P2 comes from the cache.
      expect(fresh.embedCalls, 5);
    });

    test('unknownEmbedding skips embedding the unknown clip', () async {
      final fresh = FakeEmbedder({
        for (final x in [1.0, 0.9]) wavToSamples(clip(x)).first: voice(x),
      });
      final matcher = SpeakerMatcher(fresh);

      final result = await matcher.identify(
        unknownWav: clip(1.0),
        candidates: [ref('P1', 0.9)],
        unknownEmbedding: voice(1.0),
      );

      expect(result.matchLabel, 'P1');
      // Only the reference is embedded; the unknown embedding was supplied.
      expect(fresh.embedCalls, 1);
    });
  });
}