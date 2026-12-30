import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/ondevice/speaker_matcher.dart';
import 'package:khmer_translator/ai/ondevice/voice_splitter.dart';

/// Fake embedder that derives the voice from the MEAN SIGN of the samples:
/// a mostly-positive window embeds as [1, 0] (voice A), a mostly-negative
/// one as [-1, 0] (voice B). The clip audio is a tone whose raw-sample
/// cosine similarity does not agree with the voice result: adjacent windows
/// of the same tone have raw cosine ~1 across a voice change (both halves
/// are the same tone), while the mean-sign embedding drops to -1, so the old
/// raw-sample comparison would miss every voice change.
class SignEmbedder implements VoiceEmbedder {
  int embedCalls = 0;

  @override
  Future<Float32List> embed(Float32List samples) async {
    embedCalls++;
    var sum = 0.0;
    for (final v in samples) {
      sum += v;
    }
    if (samples.isEmpty) return Float32List(0);
    return sum >= 0
        ? Float32List.fromList([1, 0])
        : Float32List.fromList([-1, 0]);
  }
}

/// Gives the windows starting at the clip's start and at [lastStart] a
/// different voice from all the others.
class EndsDifferEmbedder implements VoiceEmbedder {
  EndsDifferEmbedder(this.lastStart);

  final int lastStart;

  @override
  Future<Float32List> embed(Float32List samples) async {
    final start = samples.offsetInBytes ~/ Float32List.bytesPerElement;
    return Float32List.fromList(
        start == 0 || start == lastStart ? [-1, 0] : [1, 0]);
  }
}

/// One voice everywhere, except in the 2 s window starting at [oddStart].
class OneOddWindowEmbedder implements VoiceEmbedder {
  OneOddWindowEmbedder(this.oddStart);

  final int oddStart;

  @override
  Future<Float32List> embed(Float32List samples) async {
    final start = samples.offsetInBytes ~/ Float32List.bytesPerElement;
    final odd = start == oddStart && samples.length == VoiceSplitter.window;
    return Float32List.fromList(odd ? [-1, 0] : [1, 0]);
  }
}

/// Like [SignEmbedder], but records where in the clip each embedded window
/// starts, so tests can check which windows were embedded.
class WindowSignEmbedder extends SignEmbedder {
  final List<int> starts = [];

  @override
  Future<Float32List> embed(Float32List samples) {
    starts.add(samples.offsetInBytes ~/ Float32List.bytesPerElement);
    return super.embed(samples);
  }
}

/// [seconds] of a 1500.1 Hz tone at 16 kHz with amplitude [amp] and sign
/// [sign]: voice A is sign 1, voice B is sign -1. The 0.1 Hz offset keeps
/// every 2 s window's mean clearly on the voice's side.
Float32List tone(double seconds, {required double sign, double amp = 0.5}) {
  final n = (16000 * seconds).round();
  final samples = Float32List(n);
  for (var i = 0; i < n; i++) {
    samples[i] = sign * amp * math.sin(2 * math.pi * 1500.1 * i / 16000);
  }
  return samples;
}

/// Concatenates [parts] into one clip.
Float32List concat(List<Float32List> parts) {
  final n = parts.fold<int>(0, (sum, p) => sum + p.length);
  final out = Float32List(n);
  var at = 0;
  for (final p in parts) {
    out.setRange(at, at + p.length, p);
    at += p.length;
  }
  return out;
}

void main() {
  test('three voices A, B, C of 4.5 s each give three pieces', () async {
    final clip = concat([tone(4.5, sign: 1), tone(4.5, sign: -1), tone(4.5, sign: 1)]);
    final pieces = await VoiceSplitter(SignEmbedder()).split(clip);
    expect(pieces, hasLength(3));
    expect(pieces[0].start, 0);
    expect(pieces[2].end, clip.length);
    // Cuts land within +/-0.4 s of the 4.5 s and 9 s voice changes.
    expect(pieces[0].end, inInclusiveRange(72000 - 6400, 72000 + 6400));
    expect(pieces[1].end, inInclusiveRange(144000 - 6400, 144000 + 6400));
    // Each piece holds a single voice, so it is clean.
    expect(pieces.every((p) => p.clean), isTrue);
  });

  test('a 3.5 s clip that is half A, half B is one piece, not clean',
      () async {
    // 3.5 s: below the 4 s minimum, so it is never split, but the first and
    // last 1.5 s (A vs B) differ, so the piece is not clean.
    final clip = concat([tone(1.75, sign: 1), tone(1.75, sign: -1)]);
    final pieces = await VoiceSplitter(SignEmbedder()).split(clip);
    expect(pieces, hasLength(1));
    expect(pieces.single.start, 0);
    expect(pieces.single.end, clip.length);
    expect(pieces.single.clean, isFalse);
  });

  test('3.5 s of one voice is clean', () async {
    final clip = tone(3.5, sign: 1);
    final pieces = await VoiceSplitter(SignEmbedder()).split(clip);
    expect(pieces, hasLength(1));
    expect(pieces.single.clean, isTrue);
  });

  test('a 3.5 s piece inside a longer clip compares its first and last 1.5 s',
      () async {
    // 11 s clip: voice B for the first 0.75 s, voice A for the middle 9.5 s,
    // voice B for the last 0.75 s. Boundaries are multiples of 8000 with
    // t - 32000 >= start and end - t >= 32000, so t = 32000..144000 are
    // examined; the edge margin (40000) keeps only t = 40000..136000. The
    // B->A change at 0.75 s (12000) is examined at t = 32000 (window
    // 0..32000 is mostly B, window 32000..64000 mostly A, similarity -1),
    // but t = 32000 is within 2.5 s of the clip start, so it never cuts and
    // never fails the clean check. The A->B change at 10.25 s (164000) is
    // examined at t = 144000 (window 112000..144000 all A, window
    // 144000..176000 mostly B, similarity -1), but t = 144000 is within
    // 2.5 s of the clip end (176000 - 144000 = 32000 < 40000), so it never
    // cuts and never fails the clean check. The kept boundaries
    // t = 40000..64000 are A/A (similarity 1), t = 72000..96000 are A/B
    // (similarity -1), and t = 104000..136000 are B/B (similarity 1). The
    // lowest-similarity kept boundary is the first -1, t = 72000, so the
    // clip cuts within +/-0.4 s of 72000, giving a ~4.5 s first piece and a
    // ~6.5 s last piece. The first piece's kept boundaries are all A/A
    // (similarity 1), so it is clean; the last piece's kept boundaries
    // t = 104000..136000 are B/B (similarity 1), so it is clean too.
    const sr = 16000;
    final samples = Float32List(11 * sr);
    for (var i = 0; i < samples.length; i++) {
      // B: negative tone, A: positive tone.
      final sign = (i >= 12000 && i < 164000) ? 1.0 : -1.0;
      samples[i] = sign * 0.5 * math.sin(2 * math.pi * 1500.1 * i / sr);
    }
    final pieces = await VoiceSplitter(SignEmbedder()).split(samples);
    expect(pieces, hasLength(2));
    expect(pieces[0].start, 0);
    expect(pieces[1].end, samples.length);
    // The cut lands within +/-0.4 s of the lowest-similarity kept boundary
    // t = 72000, which sees the 0.75 s voice change.
    expect(pieces[0].end, inInclusiveRange(72000 - 6400, 72000 + 6400));
    expect(pieces.every((p) => p.clean), isTrue);
  });

  test('a 2.5 s clip causes zero grid-window embeds', () async {
    // 2.5 s: below the 4 s minimum and below the 3 s first/last check, so it
    // is one piece and no grid windows are embedded at all.
    final embedder = SignEmbedder();
    final clip = tone(2.5, sign: 1);
    final pieces = await VoiceSplitter(embedder).split(clip);
    expect(pieces, hasLength(1));
    expect(pieces.single.start, 0);
    expect(pieces.single.end, clip.length);
    expect(pieces.single.clean, isTrue);
    expect(embedder.embedCalls, 0);
  });

  test('only windows a boundary needs are embedded, each once', () async {
    final embedder = WindowSignEmbedder();
    // 9 s clip: boundaries at 2.5 s .. 6.5 s need the windows starting at
    // 0.5 s .. 6.5 s; the first and last windows are never needed.
    final pieces = await VoiceSplitter(embedder)
        .split(concat([tone(4.5, sign: 1), tone(4.5, sign: -1)]));
    expect(embedder.starts.take(13).toSet(), {for (var s = 8000; s <= 104000; s += 8000) s});
    // Then the two halves are compared once, as a whole.
    expect(embedder.starts.skip(13), [pieces[0].start, pieces[1].start]);
  });

  test('a 4.5 s clip is one clean piece without any embed', () async {
    final embedder = SignEmbedder();
    final pieces = await VoiceSplitter(embedder).split(tone(4.5, sign: 1));
    expect(pieces, hasLength(1));
    expect(pieces.single.clean, isTrue);
    expect(embedder.embedCalls, 0);
  });

  test('boundaries within 2.5 s of a clip end are ignored', () async {
    // 11 s clip. Only the first and last grid windows sound different, as
    // windows holding silence do on the tablet. They are used only by the
    // boundaries at 2 s and 9 s, both inside the edge margin.
    final samples = tone(11, sign: 1);
    final pieces = await VoiceSplitter(EndsDifferEmbedder(144000)).split(samples);
    expect(pieces, hasLength(1));
    expect(pieces.single.clean, isTrue);
  });

  test('a voice change in the middle of a 9 s clip still gives two pieces',
      () async {
    // 9 s clip: voice A for 4.5 s, voice B for 4.5 s. The change at 4.5 s is
    // more than 2.5 s from both ends, so it cuts the clip in two.
    final clip = concat([tone(4.5, sign: 1), tone(4.5, sign: -1)]);
    final pieces = await VoiceSplitter(SignEmbedder()).split(clip);
    expect(pieces, hasLength(2));
    expect(pieces[0].start, 0);
    expect(pieces[1].end, clip.length);
    // The cut lands within +/-0.4 s of the 4.5 s voice change.
    expect(pieces[0].end, inInclusiveRange(72000 - 6400, 72000 + 6400));
    expect(pieces.every((p) => p.clean), isTrue);
  });

  test('one short stretch that sounds different does not split one person',
      () async {
    // 12 s of one voice in which only the 2 s window at 6 s sounds different.
    final pieces = await VoiceSplitter(OneOddWindowEmbedder(96000)).split(tone(12, sign: 1));
    expect(pieces, hasLength(1));
    expect(pieces.single.start, 0);
    expect(pieces.single.end, 192000);
    expect(pieces.single.clean, isFalse); // not good enough to learn a voice from
  });

  test('stretches under 0.4 s are never called the same person', () async {
    final splitter = VoiceSplitter(SignEmbedder());
    expect(await splitter.soundAlike(tone(0.3, sign: 1), tone(3, sign: 1)), isFalse);
    expect(await splitter.soundAlike(tone(1, sign: 1), tone(3, sign: 1)), isTrue);
    expect(await splitter.soundAlike(tone(1, sign: 1), tone(3, sign: -1)), isFalse);
  });
}
