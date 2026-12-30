import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/audio/audio_chunk.dart';
import 'package:khmer_translator/audio/vad.dart';

const int sr = 16000;

/// Builds a synthetic signal: background noise everywhere plus tone bursts as "speech".
class Signal {
  Signal({int seed = 1, this.noiseAmp = 80}) : _rnd = math.Random(seed);
  final math.Random _rnd;
  final double noiseAmp; // uniform noise in ±noiseAmp → RMS ≈ noiseAmp / √3
  final List<int> _s = [];

  double get seconds => _s.length / sr;

  int _noise() => ((_rnd.nextDouble() * 2 - 1) * noiseAmp).round();

  void silence(double sec) {
    final n = (sec * sr).round();
    for (var i = 0; i < n; i++) {
      _s.add(_noise());
    }
  }

  /// Speech-like signal: "syllables" of 200 ms (220 Hz + 660 Hz tones, amplitude [amp])
  /// separated by 60 ms gaps of background noise. (A perfectly steady tone would slowly be
  /// absorbed into the adaptive noise floor; real speech has gaps.)
  void speech(double sec, {double amp = 4000}) {
    final n = (sec * sr).round();
    final base = _s.length;
    const period = sr * 26 ~/ 100; // 260 ms
    const voiced = sr * 20 ~/ 100; // 200 ms
    for (var i = 0; i < n; i++) {
      final t = (base + i) / sr;
      final on = i % period < voiced;
      final v = on
          ? amp * (0.7 * math.sin(2 * math.pi * 220 * t) + 0.3 * math.sin(2 * math.pi * 660 * t))
          : 0.0;
      _s.add((v + _noise()).round().clamp(-32768, 32767));
    }
  }

  /// Digital silence (quieter than the background noise).
  void zeros(double sec) => _s.addAll(List.filled((sec * sr).round(), 0));

  /// Phrased speech for [total] seconds: 1.35 s of speech followed by 0.15 s of plain
  /// background noise, repeated. Real speech has pauses; a tone with no (or only tiny)
  /// pauses is correctly absorbed into the adaptive noise floor after 4 s.
  void phrasedSpeech(double total, {double amp = 4000}) {
    var done = 0.0;
    while (done < total) {
      final phrase = math.min(1.35, total - done);
      speech(phrase, amp: amp);
      done += phrase;
      if (done < total) {
        silence(math.min(0.15, total - done));
        done += 0.15;
      }
    }
  }

  Int16List build() => Int16List.fromList(_s);
}

class Fed {
  Fed(this.chunks, this.end);
  final List<AudioChunk> chunks;
  final DateTime end;
}

final DateTime t0 = DateTime.utc(2026, 1, 1, 12);

/// Feeds [samples] to [vad] in pieces of [piece] samples with a virtual clock that starts at
/// [start] (time of sample 0).
Fed feed(Vad vad, Int16List samples, {int piece = 1600, DateTime? start}) {
  final begin = start ?? t0;
  final out = <AudioChunk>[];
  var fed = 0;
  while (fed < samples.length) {
    final n = math.min(piece, samples.length - fed);
    fed += n;
    final now = begin.add(Duration(microseconds: fed * 1000000 ~/ sr));
    out.addAll(vad.add(Int16List.sublistView(samples, fed - n, fed), now));
  }
  return Fed(out, begin.add(Duration(microseconds: fed * 1000000 ~/ sr)));
}

double secSince(DateTime t) => t.difference(t0).inMicroseconds / 1e6;

void main() {
  group('Vad', () {
    test('detects one utterance with sensible boundaries', () {
      final sig = Signal()
        ..silence(1.0)
        ..speech(2.0)
        ..silence(1.5);
      final vad = Vad();
      final r = feed(vad, sig.build());
      expect(r.chunks, hasLength(1));
      final c = r.chunks.single;
      // Trigger at ~1.09 s (3 speech frames), 13 frames (~0.39 s) of pre-roll → ~0.69 s.
      expect(secSince(c.startedAt), closeTo(0.69, 0.05));
      // Ends ~240 ms after the speech stops (3.0 s).
      final end = secSince(c.startedAt) + c.duration;
      expect(end, closeTo(3.24, 0.06));
      expect(c.sampleRate, sr);
      expect(c.samples.length % 480, 0); // whole 30 ms frames
      expect(vad.isSpeaking, isFalse);
    });

    test('several utterances separated by pauses', () {
      final sig = Signal(seed: 2)..silence(0.6);
      for (var i = 0; i < 3; i++) {
        sig
          ..speech(1.2)
          ..silence(1.2);
      }
      final r = feed(Vad(), sig.build());
      expect(r.chunks, hasLength(3));
      for (var i = 0; i < 3; i++) {
        final speechStart = 0.6 + i * 2.4;
        expect(secSince(r.chunks[i].startedAt), closeTo(speechStart - 0.3, 0.06));
        expect(r.chunks[i].duration, closeTo(1.2 + 0.3 + 0.24, 0.08));
      }
    });

    test('short pauses inside an utterance do not split it', () {
      final sig = Signal(seed: 3)
        ..silence(0.5)
        ..speech(1.0)
        ..silence(0.4) // < 700 ms
        ..speech(1.0)
        ..silence(1.2);
      final r = feed(Vad(), sig.build());
      expect(r.chunks, hasLength(1));
      expect(r.chunks.single.duration, closeTo(0.3 + 2.4 + 0.24, 0.08));
    });

    test('short blips are dropped', () {
      final sig = Signal(seed: 4)..silence(0.5);
      for (var i = 0; i < 5; i++) {
        sig
          ..speech(0.09) // a cough / door knock: ~3 voiced frames, below the minimum
          ..silence(1.0);
      }
      final vad = Vad();
      final r = feed(vad, sig.build());
      expect(r.chunks, isEmpty);
      expect(vad.flush(r.end), isNull);
    });

    test('speech shorter than the 8-frame minimum is dropped, longer is kept', () {
      final short = Signal(seed: 5)
        ..silence(0.5)
        ..speech(0.15) // ~5 voiced frames < the 8-frame minimum
        ..silence(1.0);
      expect(feed(Vad(), short.build()).chunks, isEmpty);

      final long = Signal(seed: 5)
        ..silence(0.5)
        ..speech(0.6) // ~13 voiced frames
        ..silence(1.0);
      expect(feed(Vad(), long.build()).chunks, hasLength(1));
    });

    test('noise alone never triggers, and the meter stays low', () {
      final sig = Signal(seed: 6, noiseAmp: 300)..silence(10);
      final vad = Vad(sensitivity: 1.0);
      final r = feed(vad, sig.build());
      expect(r.chunks, isEmpty);
      expect(vad.isSpeaking, isFalse);
      expect(vad.level, lessThan(0.4));
    });

    test('meter rises during speech', () {
      final sig = Signal(seed: 7)
        ..silence(0.5)
        ..speech(0.5);
      final vad = Vad();
      feed(vad, sig.build());
      expect(vad.isSpeaking, isTrue);
      expect(vad.level, greaterThan(0.6));
      expect(vad.level, lessThanOrEqualTo(1.0));
    });

    test('sensitivity: quiet speech is ignored at the lowest sensitivity, heard at default and high', () {
      Signal quiet() => Signal(seed: 8, noiseAmp: 60)
        ..silence(0.6)
        ..speech(1.5, amp: 330) // RMS ≈ 0.54 * 330 ≈ 180
        ..silence(1.2);
      expect(feed(Vad(sensitivity: 0.0), quiet().build()).chunks, isEmpty);
      expect(feed(Vad(sensitivity: 0.5), quiet().build()).chunks, hasLength(1));
      expect(feed(Vad(sensitivity: 1.0), quiet().build()).chunks, hasLength(1));
      final v = Vad()..sensitivity = 7;
      expect(v.sensitivity, 1.0);
    });

    test('20 s max length: cut at the quietest frame in the last 2 s, remainder carried', () {
      // Phrased speech (1.35 s bursts with 0.15 s noise pauses) keeps the utterance alive;
      // the deliberate quietest moment (digital zeros, 19.50–19.59 s) is quieter than the
      // phrase pauses, so the 20 s cut lands inside it.
      final sig = Signal(seed: 9)
        ..silence(1.0)
        ..phrasedSpeech(18.5)
        ..zeros(0.09) // the quietest moment: 19.50-19.59 s
        ..phrasedSpeech(5.0)
        ..silence(1.5);
      final r = feed(Vad(), sig.build());
      expect(r.chunks, hasLength(2));
      final a = r.chunks[0], b = r.chunks[1];
      expect(a.duration, lessThanOrEqualTo(20.0 + 0.011));
      // Utterance starts ~0.7 s; dip is at 19.5–19.59 s → head ends inside the dip.
      final aEnd = secSince(a.startedAt) + a.duration;
      expect(aEnd, inInclusiveRange(19.5, 19.62));
      // The second chunk continues seamlessly where the first ended.
      expect(b.startedAt.difference(a.startedAt).inMicroseconds,
          closeTo(a.duration * 1e6, 2));
      final bEnd = secSince(b.startedAt) + b.duration;
      expect(bEnd, closeTo(24.59 + 0.24, 0.08));
    });

    test('a 15 s sentence stays in one piece', () {
      final sig = Signal(seed: 11)
        ..silence(1.0)
        ..phrasedSpeech(15)
        ..silence(1.5);
      final r = feed(Vad(), sig.build());
      expect(r.chunks, hasLength(1));
      expect(r.chunks.single.duration, greaterThanOrEqualTo(15.0));
    });

    test('very long monologue is split into chunks of at most 20 s, losing nothing', () {
      final sig = Signal(seed: 10)
        ..silence(0.6)
        ..phrasedSpeech(70)
        ..silence(1.5);
      final r = feed(Vad(), sig.build());
      expect(r.chunks.length, greaterThanOrEqualTo(4));
      var total = 0.0;
      for (var i = 0; i < r.chunks.length; i++) {
        expect(r.chunks[i].duration, lessThanOrEqualTo(20.0 + 0.011));
        if (i > 0) {
          final prev = r.chunks[i - 1];
          final gap = r.chunks[i].startedAt.difference(prev.startedAt).inMicroseconds / 1e6 -
              prev.duration;
          expect(gap.abs(), lessThan(1e-4));
        }
        total += r.chunks[i].duration;
      }
      expect(total, closeTo(0.3 + 70 + 0.24, 0.1));
    });

    test('flush emits an in-progress utterance >= 0.5 s', () {
      final sig = Signal(seed: 11)
        ..silence(0.6)
        ..speech(1.0);
      final vad = Vad();
      final r = feed(vad, sig.build());
      expect(r.chunks, isEmpty);
      expect(vad.isSpeaking, isTrue);
      final c = vad.flush(r.end);
      expect(c, isNotNull);
      expect(c!.duration, closeTo(1.3, 0.06));
      expect(secSince(c.startedAt), closeTo(0.3, 0.05));
      expect(vad.isSpeaking, isFalse);
      expect(vad.level, 0);
      expect(vad.flush(r.end), isNull); // nothing left
    });

    test('flush drops utterances without enough speech', () {
      final sig = Signal(seed: 12)
        ..silence(0.6)
        ..speech(0.2); // starts an utterance, but only ~7 speech frames (< 8)
      final vad = Vad();
      final r = feed(vad, sig.build());
      expect(vad.isSpeaking, isTrue);
      expect(vad.flush(r.end), isNull);
      expect(vad.isSpeaking, isFalse);
    });

    test('reset drops the in-progress utterance but keeps working', () {
      final vad = Vad();
      final first = Signal(seed: 13)
        ..silence(0.6)
        ..speech(1.5);
      final r1 = feed(vad, first.build());
      expect(vad.isSpeaking, isTrue);
      final floor = vad.noiseFloor;
      vad.reset();
      expect(vad.isSpeaking, isFalse);
      expect(vad.level, 0);
      expect(vad.noiseFloor, floor); // calibration kept

      final second = Signal(seed: 14)
        ..silence(1.0)
        ..speech(1.0)
        ..silence(1.0);
      final r2 = feed(vad, second.build(), start: r1.end);
      expect(r2.chunks, hasLength(1)); // only the new utterance, not the dropped one
      expect(r2.chunks.single.duration, closeTo(1.54, 0.08));
      expect(r2.chunks.single.startedAt.difference(r1.end).inMilliseconds,
          closeTo(700, 50));
    });

    test('result does not depend on how the stream is chunked', () {
      final samples = (Signal(seed: 15)
            ..silence(0.7)
            ..speech(1.3)
            ..silence(1.0)
            ..speech(2.0)
            ..silence(1.0))
          .build();
      final a = feed(Vad(), samples, piece: 1600).chunks;
      final b = feed(Vad(), samples, piece: 333).chunks;
      final c = feed(Vad(), samples, piece: 7).chunks;
      expect(a, hasLength(2));
      for (final other in [b, c]) {
        expect(other, hasLength(a.length));
        for (var i = 0; i < a.length; i++) {
          expect(other[i].samples, a[i].samples);
          expect(other[i].startedAt.difference(a[i].startedAt).inMicroseconds.abs(),
              lessThan(100));
        }
      }
    });

    test('a persistent loud noise source is absorbed into the floor', () {
      // Noise steps up from quiet to loud (fan switched on): after a while it must stop
      // counting as speech.
      final sig = Signal(seed: 16, noiseAmp: 60)..silence(0.5);
      final vad = Vad();
      feed(vad, sig.build());
      final loud = Signal(seed: 17, noiseAmp: 1500)..silence(40);
      final r = feed(vad, loud.build(), start: t0.add(const Duration(milliseconds: 500)));
      expect(vad.isSpeaking, isFalse);
      expect(vad.noiseFloor, greaterThan(500));
      // Then real speech over the fan is still detected.
      final talk = Signal(seed: 18, noiseAmp: 1500)
        ..speech(1.5, amp: 8000)
        ..silence(1.5);
      final r2 = feed(vad, talk.build(), start: r.end);
      expect(r2.chunks, hasLength(1));
    });

    test('long utterance with periodic dips is kept as one chunk', () {
      // 1 s noise, then 9 s of phrased speech (1.35 s bursts separated by 0.15 s pauses of
      // plain background noise), then 2 s noise. The pauses must not end the utterance.
      final sig = Signal(seed: 42)
        ..silence(1.0)
        ..phrasedSpeech(9.0)
        ..silence(2.0);
      final r = feed(Vad(), sig.build());
      expect(r.chunks, hasLength(1));
      final c = r.chunks.single;
      // The utterance covers the speech plus pre-roll and tail.
      expect(c.duration, greaterThanOrEqualTo(8.5));
      expect(secSince(c.startedAt), closeTo(0.7, 0.1));
    });

    test('slowly swinging noise never triggers', () {
      // 60 s of noise whose level swings ±40% (period 8 s): the adaptive floor tracks it.
      final rnd = math.Random(43);
      final samples = <int>[];
      const n = 60 * sr;
      for (var i = 0; i < n; i++) {
        final t = i / sr;
        final amp = 100 * (1 + 0.4 * math.sin(2 * math.pi * t / 8));
        samples.add(((rnd.nextDouble() * 2 - 1) * amp).round());
      }
      final vad = Vad();
      final r = feed(vad, Int16List.fromList(samples));
      expect(r.chunks, isEmpty);
      expect(vad.isSpeaking, isFalse);
    });

    test('noise stepping up 5x does not leave an utterance open', () {
      final sig = Signal(seed: 44, noiseAmp: 100)..silence(1.0);
      final vad = Vad();
      feed(vad, sig.build());
      // Step up 5x and stay: rms ≈ 289 vs a start threshold of ≈ 460. The sustained level
      // raises the adaptive floor within ~4 s, so the utterance must end well before 6 s.
      final loud = Signal(seed: 45, noiseAmp: 500)..silence(30);
      final r = feed(vad, loud.build(), start: t0.add(const Duration(milliseconds: 1000)));
      expect(vad.isSpeaking, isFalse);
      // Whatever was emitted, it must have ended at most 23 s after the step: with the
      // held floor the utterance can only end at the 20 s cut (plus a little).
      for (final c in r.chunks) {
        final end = secSince(c.startedAt) + c.duration;
        expect(end, lessThanOrEqualTo(1.0 + 23.0));
      }
    });

    test('continuous 10 s tone with no pauses is one chunk, not absorbed', () {
      // 1 s of noise (rms 30), then 10 s of a continuous 200 Hz tone at rms 1000 with NO
      // pauses, then 2 s of noise. The floor must not rise while the tone is on, so the
      // whole tone stays one utterance (the 20 s cut only splits at 20 s).
      final rnd = math.Random(50);
      final samples = <int>[];
      void noise(double sec) {
        final n = (sec * sr).round();
        for (var i = 0; i < n; i++) {
          samples.add(((rnd.nextDouble() * 2 - 1) * 52).round()); // uniform ±52 → rms ≈ 30
        }
      }
      void tone(double sec) {
        final n = (sec * sr).round();
        final base = samples.length;
        for (var i = 0; i < n; i++) {
          final t = (base + i) / sr;
          samples.add((1414 * math.sin(2 * math.pi * 200 * t) + (rnd.nextDouble() * 2 - 1) * 52)
              .round()
              .clamp(-32768, 32767));
        }
      }
      noise(1.0);
      tone(10.0);
      noise(2.0);
      final vad = Vad();
      final r = feed(vad, Int16List.fromList(samples));
      expect(r.chunks, hasLength(1));
      expect(r.chunks.single.duration, greaterThanOrEqualTo(9.8));
      expect(vad.isSpeaking, isFalse); // the trailing noise ended the utterance
    });

    test('0.3 s of clear speech is kept', () {
      final sig = Signal(seed: 46)
        ..silence(0.5)
        ..speech(0.3) // ~11 voiced frames ≥ the 8-frame minimum
        ..silence(1.0);
      final r = feed(Vad(), sig.build());
      expect(r.chunks, hasLength(1));
      expect(r.chunks.single.duration, greaterThanOrEqualTo(0.3));
    });

    group('early chunks', () {
      test('early chunk matches the final chunk after a full pause', () {
        final sig = Signal(seed: 60)
          ..silence(0.6)
          ..speech(1.5)
          ..zeros(1.5);
        final vad = Vad();
        final early = <AudioChunk>[];
        var cancelled = 0;
        vad.onEarlyChunk = early.add;
        vad.onEarlyCancelled = () => cancelled++;
        final r = feed(vad, sig.build());

        expect(early, hasLength(1));
        expect(r.chunks, hasLength(1));
        // Byte-identical audio and the same start time as the final chunk.
        expect(early.single.samples, r.chunks.single.samples);
        expect(early.single.startedAt, r.chunks.single.startedAt);
        expect(early.single.sampleRate, r.chunks.single.sampleRate);
        expect(cancelled, 0); // ended normally: no cancellation

        // A second utterance that ends normally after an early chunk must not cancel:
        // the outstanding flag is cleared when the first utterance finishes.
        final sig2 = Signal(seed: 65)
          ..speech(1.0)
          ..zeros(1.5);
        final r2 = feed(vad, sig2.build(), start: r.end);
        expect(r2.chunks, hasLength(1));
        expect(early.length, 2);
        expect(cancelled, 0);
      });

      test('300 ms pause inside speech: early, then cancelled, then one final chunk', () {
        // A 300 ms pause is 10 frames of digital silence; the synthetic speech signal
        // has 60 ms noise gaps that can count as speech and reset the silence run, so
        // the pause is fed as pure zeros to guarantee a clean 10-frame run.
        final sig = Signal(seed: 61)
          ..silence(0.5)
          ..speech(1.0)
          ..zeros(0.3)
          ..speech(1.0)
          ..zeros(1.2);
        final vad = Vad();
        final early = <AudioChunk>[];
        var cancelled = 0;
        vad.onEarlyChunk = early.add;
        vad.onEarlyCancelled = () => cancelled++;
        final r = feed(vad, sig.build());

        expect(early, hasLength(2)); // one per pause
        expect(cancelled, 1);
        expect(r.chunks, hasLength(1));
        expect(early.last.samples, r.chunks.single.samples);
        final c = r.chunks.single;
        expect(c.samples.length, greaterThan(early.first.samples.length));
        expect(Int16List.fromList(c.samples.sublist(0, early.first.samples.length)),
            early.first.samples);
      });

      test('360 ms pause inside speech: early, then cancelled, then one final chunk', () {
        // Same as above with a 12-frame pause, long enough that even a noise frame in
        // the synthetic speech gaps cannot break the silence run.
        final sig = Signal(seed: 66)
          ..silence(0.5)
          ..speech(1.0)
          ..zeros(0.36)
          ..speech(1.0)
          ..zeros(1.2);
        final vad = Vad();
        final early = <AudioChunk>[];
        var cancelled = 0;
        vad.onEarlyChunk = early.add;
        vad.onEarlyCancelled = () => cancelled++;
        final r = feed(vad, sig.build());

        expect(early, hasLength(2)); // one per pause
        expect(cancelled, 1);
        expect(r.chunks, hasLength(1));
        expect(early.last.samples, r.chunks.single.samples);
        final c = r.chunks.single;
        expect(c.samples.length, greaterThan(early.first.samples.length));
        expect(Int16List.fromList(c.samples.sublist(0, early.first.samples.length)),
            early.first.samples);
      });

      test('too short speech gives no early chunk', () {
        final sig = Signal(seed: 62)
          ..silence(0.5)
          ..speech(0.15) // ~5 voiced frames < the 8-frame minimum
          ..zeros(1.0);
        final vad = Vad();
        final early = <AudioChunk>[];
        var cancelled = 0;
        vad.onEarlyChunk = early.add;
        vad.onEarlyCancelled = () => cancelled++;
        final r = feed(vad, sig.build());

        expect(early, isEmpty);
        expect(cancelled, 0);
        expect(r.chunks, isEmpty);
        expect(vad.droppedShort, 1); // the early preview does not count drops
      });

      test('reset with an outstanding early chunk cancels once', () {
        final sig = Signal(seed: 63)
          ..silence(0.6)
          ..speech(1.5)
          ..zeros(0.3); // 10 silent frames: an early chunk was handed out
        final vad = Vad();
        final early = <AudioChunk>[];
        var cancelled = 0;
        vad.onEarlyChunk = early.add;
        vad.onEarlyCancelled = () => cancelled++;
        final r = feed(vad, sig.build());
        expect(early, hasLength(1));
        expect(vad.isSpeaking, isTrue);

        vad.reset();
        expect(cancelled, 1);
        vad.reset(); // nothing outstanding anymore
        expect(cancelled, 1);
        expect(r.chunks, isEmpty);
      });

      test('final chunks are the same with and without callbacks set', () {
        final samples = (Signal(seed: 64)
              ..silence(0.7)
              ..speech(1.3)
              ..silence(1.0)
              ..speech(2.0)
              ..silence(1.0))
            .build();
        final plain = feed(Vad(), samples).chunks;
        final hooked = Vad();
        hooked.onEarlyChunk = (_) {};
        hooked.onEarlyCancelled = () {};
        final withCallbacks = feed(hooked, samples).chunks;

        expect(plain, hasLength(2));
        expect(withCallbacks, hasLength(plain.length));
        for (var i = 0; i < plain.length; i++) {
          expect(withCallbacks[i].samples, plain[i].samples);
          expect(withCallbacks[i].startedAt, plain[i].startedAt);
        }
      });
    });
  });
}
