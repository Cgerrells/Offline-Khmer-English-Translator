import 'dart:typed_data';

import 'wav.dart';

/// One utterance cut out of the live audio stream by the VAD (mono 16-bit PCM).
class AudioChunk {
  AudioChunk({
    required this.samples,
    required this.startedAt,
    this.sampleRate = 16000,
  });

  /// Mono samples, normally 16 kHz.
  final Int16List samples;
  final int sampleRate;

  /// Wall-clock time of the first sample.
  final DateTime startedAt;

  /// Length in seconds.
  double get duration => sampleRate > 0 ? samples.length / sampleRate : 0;

  Uint8List toWav() => encodeWav(samples, sampleRate: sampleRate);

  /// Sub-range by seconds, clamped to the chunk (NaN/infinite inputs are tolerated).
  /// Used to cut speaker reference clips.
  Int16List slice(double startSec, double endSec) {
    if (samples.isEmpty || sampleRate <= 0) return Int16List(0);
    final total = duration;
    final s = startSec.isFinite ? startSec.clamp(0.0, total) : 0.0;
    final e = endSec.isFinite ? endSec.clamp(0.0, total) : total;
    final n = samples.length;
    final lo = (s * sampleRate).round().clamp(0, n);
    final hi = (e * sampleRate).round().clamp(lo, n);
    if (hi <= lo) return Int16List(0);
    return Int16List.fromList(samples.sublist(lo, hi));
  }

  @override
  String toString() =>
      'AudioChunk(${duration.toStringAsFixed(2)} s @ $sampleRate Hz, $startedAt)';
}
