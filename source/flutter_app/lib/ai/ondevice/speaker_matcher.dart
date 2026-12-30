import 'dart:math' as math;
import 'dart:typed_data';

import '../translation_types.dart';
import 'sota_asr.dart';

/// Turns mono 16 kHz float samples in -1..1 into a fixed-size voice embedding.
abstract class VoiceEmbedder {
  Future<Float32List> embed(Float32List samples);
}

/// Cosine similarity of two embeddings; 0 for empty or zero vectors.
double cosineSimilarity(Float32List a, Float32List b) {
  if (a.isEmpty || b.isEmpty || a.length != b.length) return 0;
  var dot = 0.0;
  var na = 0.0;
  var nb = 0.0;
  for (var i = 0; i < a.length; i++) {
    dot += a[i] * b[i];
    na += a[i] * a[i];
    nb += b[i] * b[i];
  }
  if (na == 0 || nb == 0) return 0;
  return dot / math.sqrt(na * nb);
}

/// Matches an unknown voice clip against named reference clips by embedding
/// similarity, entirely on the device.
///
/// [identify] has the same input and result shape as
/// `TranslationService.identify`: it returns an [IdentifyResult] whose
/// `matchLabel` is the best candidate's label when the best cosine similarity
/// is at or above [threshold], and `null` (the "nobody" answer) otherwise.
class SpeakerMatcher {
  SpeakerMatcher(this.embedder, {this.threshold = 0.55});

  final VoiceEmbedder embedder;

  /// Minimum cosine similarity to accept a match.
  final double threshold;

  /// Reference clips already embedded, keyed by candidate label. Each entry
  /// holds a content fingerprint of the WAV bytes plus the embedding, so the
  /// cache hits even when the caller passes a fresh [Uint8List] with equal
  /// bytes, and there is at most one entry per label.
  final Map<String, _CacheEntry> _cache = {};

  /// Matches [unknownWav] against [candidates]. A person with several clips
  /// counts by their best clip. Clips that are not readable WAV or shorter
  /// than 0.5 s match nobody.
  ///
  /// When [unknownEmbedding] is given it is used directly and [unknownWav]
  /// is not embedded again.
  Future<IdentifyResult> identify({
    required Uint8List unknownWav,
    required List<SpeakerReference> candidates,
    Float32List? unknownEmbedding,
  }) async {
    final Float32List unknownVec;
    if (unknownEmbedding != null) {
      unknownVec = unknownEmbedding;
    } else {
      final unknown = _samplesOrNull(unknownWav);
      if (unknown == null) return const IdentifyResult(null, MatchConfidence.low);
      unknownVec = await embedder.embed(unknown);
    }

    final best = await bestMatch(unknownVec, candidates);
    if (best == null || best.score < threshold) {
      return const IdentifyResult(null, MatchConfidence.low);
    }
    final confidence = best.score >= 0.75
        ? MatchConfidence.high
        : (best.score >= 0.65 ? MatchConfidence.medium : MatchConfidence.low);
    return IdentifyResult(best.label, confidence);
  }

  /// The readable candidate whose embedding is most similar to [embedding],
  /// with its cosine similarity. No threshold is applied: the result is null
  /// only when no candidate scores above 0 (unreadable clips score 0 and are
  /// skipped).
  Future<({String label, double score})?> bestMatch(
    Float32List embedding,
    List<SpeakerReference> candidates,
  ) async {
    String? bestLabel;
    var bestScore = 0.0;
    for (final candidate in candidates) {
      final reference = _samplesOrNull(candidate.wav);
      if (reference == null) continue;
      final candidateEmbedding =
          await _embedCached(candidate.label, candidate.wav, reference);
      final score = cosineSimilarity(embedding, candidateEmbedding);
      if (score > bestScore) {
        bestScore = score;
        bestLabel = candidate.label;
      }
    }
    if (bestLabel == null) return null;
    return (label: bestLabel, score: bestScore);
  }

  /// Decodes [wav] to mono 16 kHz samples, or null when it is not readable WAV
  /// or shorter than 0.5 s.
  Float32List? _samplesOrNull(Uint8List wav) {
    try {
      final samples = wavToSamples(wav);
      if (samples.length < 8000) return null; // 0.5 s at 16 kHz
      return samples;
    } on FormatException {
      return null;
    }
  }

  /// Embeds [wav] for [label], reusing the cached embedding when the label
  /// and the content fingerprint of the bytes match, so each reference clip
  /// is embedded only once per distinct content. Changed bytes for the same
  /// label replace the cached entry.
  Future<Float32List> _embedCached(
      String label, Uint8List wav, Float32List reference) async {
    final fingerprint = _fingerprint(wav);
    final cached = _cache[label];
    if (cached != null && cached.fingerprint == fingerprint) {
      return cached.embedding;
    }
    final embedding = await embedder.embed(reference);
    _cache[label] = _CacheEntry(fingerprint, embedding);
    return embedding;
  }

  /// Content fingerprint of [bytes]: its length plus a 64-bit FNV-1a style
  /// hash over every byte.
  static int _fingerprint(Uint8List bytes) {
    var hash = 0xcbf29ce484222325;
    for (final b in bytes) {
      hash ^= b;
      hash = (hash * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
    }
    return (hash ^ bytes.length) & 0xFFFFFFFFFFFFFFFF;
  }
}

/// A cached reference embedding with a content fingerprint of its WAV bytes.
class _CacheEntry {
  const _CacheEntry(this.fingerprint, this.embedding);

  final int fingerprint;
  final Float32List embedding;
}