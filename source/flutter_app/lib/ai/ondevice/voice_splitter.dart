import 'dart:math' as math;
import 'dart:typed_data';

import 'speaker_matcher.dart';

/// One stretch of a clip that probably holds a single voice.
class VoicePiece {
  const VoicePiece(this.start, this.end, this.clean, {this.samples});

  /// Start sample index into the clip.
  final int start;

  /// End sample index (exclusive) into the clip.
  final int end;

  /// False when a boundary inside the piece (or, for pieces of 3 s to under
  /// 4 s, between their first and last 1.5 s) is not clearly the same voice.
  final bool clean;

  /// This piece's own sound when it is not simply cut from the clip (for
  /// example one person's track from the overlap splitter). Null when the
  /// piece is just [start]..[end] of the clip.
  final Float32List? samples;
}

/// Splits mono 16 kHz float samples into pieces that each hold one voice.
///
/// The clip is scanned on a 0.5 s grid with 2 s windows. Where the voice
/// changes (cosine similarity of the windows around a boundary drops below
/// [cutThreshold]) the clip is cut at the quietest 30 ms frame near the
/// boundary, and both halves are scanned again. A short window can mistake one
/// person's voice for two, so neighbouring pieces that sound alike as a whole
/// (at least [sameVoiceThreshold]) are joined again. Pieces only come from clips
/// of at least 4 s; shorter clips are one piece. A piece is clean when every
/// boundary inside it has similarity at least [cleanThreshold]; pieces of 3 s
/// to under 4 s instead compare their first and last 1.5 s.
class VoiceSplitter {
  VoiceSplitter(this.embedder);

  final VoiceEmbedder embedder;

  /// Window length: 2 s at 16 kHz.
  static const int window = 32000;

  /// Grid step between boundaries: 0.5 s at 16 kHz.
  static const int step = 8000;

  /// Below this similarity at a boundary, the clip is cut there.
  static const double cutThreshold = 0.25;

  /// At or above this similarity a boundary keeps its piece clean.
  static const double cleanThreshold = 0.35;

  /// At or above this similarity two whole stretches are the same person.
  /// Measured on 390 one-voice and 233 two-person clips: wrong cuts fall from
  /// 6.7% to 3.6%, and real changes of person are kept but for about 1 in 100.
  static const double sameVoiceThreshold = 0.5;

  /// Stretches shorter than this are too short to compare as a whole.
  static const int minComparable = 6400; // 0.4 s

  /// Clips shorter than this are never split.
  static const int minSplittableLength = 64000; // 4 s

  /// Boundaries within this distance of the examined range's ends are ignored:
  /// the first and last windows of a clip often hold silence, which drops
  /// similarity even for one speaker.
  static const int edgeMargin = 40000; // 2.5 s

  /// Splits [samples] into pieces. Each grid window is embedded at most
  /// once, the first time a boundary needs it, and reused everywhere after.
  Future<List<VoicePiece>> split(Float32List samples) async {
    final n = samples.length;

    if (n < minSplittableLength) {
      // Short clips are one piece, but pieces of 3 s to under 4 s still get
      // the first/last 1.5 s cleanliness check, which embeds its own halves.
      // No grid windows are embedded: short clips never use them.
      final clean = await _isClean(samples, 0, n, const [], (int t) async => 1);
      return [VoicePiece(0, n, clean)];
    }

    // Each grid window is embedded the first time a boundary needs it and
    // then reused: window start s covers boundaries s + window ..
    // s + window + step - 1. Windows no boundary asks for are never embedded.
    final embeddings = <int, Future<Float32List>>{};

    Future<Float32List?> windowAt(int s) {
      if (s < 0 || s + window > n) return Future.value(null);
      return embeddings.putIfAbsent(
        s,
        () => embedder.embed(Float32List.sublistView(samples, s, s + window)),
      );
    }

    // Similarity at each boundary t: window ending at t vs window starting at t.
    Future<double> similarityAt(int t) async {
      final a = await windowAt(t - window);
      final b = await windowAt(t);
      if (a == null || b == null) return 1; // empty embedding counts as 1
      return cosineSimilarity(a, b);
    }

    // Boundaries on the grid with t - window >= start and t + window <= end,
    // and at least [edgeMargin] from both ends of the range being examined.
    // Starts at the first multiple of step at or after start + window, so
    // embeddings[t] is always a cached window even after a cut moved start
    // off the grid.
    List<int> boundaries(int start, int end) {
      final out = <int>[];
      var t = start + window;
      final remainder = t % step;
      if (remainder != 0) t += step - remainder;
      for (; t + window <= end; t += step) {
        if (t - start < edgeMargin || end - t < edgeMargin) continue;
        out.add(t);
      }
      return out;
    }

    final pieces = <VoicePiece>[];
    await _splitRange(samples, 0, n, boundaries, similarityAt, pieces);
    return _joinSameVoice(samples, pieces);
  }

  /// True when [a] and [b] are both long enough to compare and sound like the
  /// same person.
  Future<bool> soundAlike(Float32List a, Float32List b) async {
    if (a.length < minComparable || b.length < minComparable) return false;
    final first = await embedder.embed(a);
    final second = await embedder.embed(b);
    if (first.isEmpty || second.isEmpty) return false;
    return cosineSimilarity(first, second) >= sameVoiceThreshold;
  }

  /// Joins neighbouring pieces that sound alike as a whole. A joined piece is
  /// never clean: something in it looked like a change of voice.
  Future<List<VoicePiece>> _joinSameVoice(
      Float32List samples, List<VoicePiece> pieces) async {
    if (pieces.length < 2) return pieces;
    final out = <VoicePiece>[pieces.first];
    for (final next in pieces.skip(1)) {
      final last = out.last;
      if (await soundAlike(
        Float32List.sublistView(samples, last.start, last.end),
        Float32List.sublistView(samples, next.start, next.end),
      )) {
        out[out.length - 1] = VoicePiece(last.start, next.end, false);
      } else {
        out.add(next);
      }
    }
    return out;
  }

  Future<void> _splitRange(
    Float32List samples,
    int start,
    int end,
    List<int> Function(int start, int end) boundaries,
    Future<double> Function(int t) similarityAt,
    List<VoicePiece> pieces,
  ) async {
    final bounds = boundaries(start, end);
    if (bounds.isEmpty) {
      pieces.add(VoicePiece(
          start, end, await _isClean(samples, start, end, const [], similarityAt)));
      return;
    }

    // Lowest similarity on this range's boundaries.
    var lowest = 1.0;
    var lowestT = bounds.first;
    for (final t in bounds) {
      final sim = await similarityAt(t);
      if (sim < lowest) {
        lowest = sim;
        lowestT = t;
      }
    }

    if (lowest >= cutThreshold) {
      pieces.add(
          VoicePiece(start, end, await _isClean(samples, start, end, bounds, similarityAt)));
      return;
    }

    // Cut at the quietest 30 ms frame within +/-0.4 s of the boundary.
    final cut = _quietestCut(samples, lowestT);
    await _splitRange(samples, start, cut, boundaries, similarityAt, pieces);
    await _splitRange(samples, cut, end, boundaries, similarityAt, pieces);
  }

  /// Start of the quietest 30 ms frame within +/-0.4 s of boundary [t].
  int _quietestCut(Float32List samples, int t) {
    const frame = 480; // 30 ms at 16 kHz
    const reach = 6400; // 0.4 s at 16 kHz
    final lo = math.max(0, t - reach);
    final hi = math.min(samples.length - frame, t + reach);
    var best = t;
    var bestEnergy = double.infinity;
    // Frames centered across the whole +/-0.4 s range, stepping one frame
    // (30 ms) at a time so no audio is skipped.
    for (var c = lo + frame ~/ 2; c + frame ~/ 2 <= hi; c += frame) {
      final a = c - frame ~/ 2;
      var e = 0.0;
      for (var i = a; i < a + frame; i++) {
        final v = samples[i];
        e += v * v;
      }
      if (e < bestEnergy) {
        bestEnergy = e;
        best = a;
      }
    }
    return best;
  }

  /// A piece is clean when every boundary inside it has similarity at least
  /// [cleanThreshold]. Pieces of 3 s to under 4 s have no boundaries inside
  /// (they were never split), so their first and last 1.5 s are embedded and
  /// compared instead. Shorter pieces are clean.
  Future<bool> _isClean(Float32List samples, int start, int end,
      List<int> boundaries, Future<double> Function(int t) similarityAt) async {
    for (final t in boundaries) {
      if (t <= start || t >= end) continue;
      if (t - start < edgeMargin || end - t < edgeMargin) continue;
      if (await similarityAt(t) < cleanThreshold) {
        return false;
      }
    }
    final len = end - start;
    if (len >= 48000 && len < minSplittableLength) {
      // 3 s to under 4 s: compare the first and last 1.5 s.
      const half = 24000; // 1.5 s at 16 kHz
      final first = await embedder.embed(
        Float32List.sublistView(samples, start, start + half),
      );
      final last = await embedder.embed(
        Float32List.sublistView(samples, end - half, end),
      );
      if (first.isEmpty || last.isEmpty) return true; // empty counts as 1
      return cosineSimilarity(first, last) >= cleanThreshold;
    }
    return true;
  }
}