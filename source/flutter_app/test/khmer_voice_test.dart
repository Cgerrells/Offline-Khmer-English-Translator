import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/tts/khmer_voice.dart';

/// Plans [frames] frames; each value says which channel and frame it is. The sound
/// of a window is the frame numbers it was given, wrong within [reach] frames of a cut
/// edge, like the real model.
class FakeModel implements KhmerVoiceModel {
  FakeModel(this.frames, {this.secondsPerWindow = 0});

  final int frames;
  final double secondsPerWindow;

  static const int reach = 12;

  Int64List? ids;
  double? lengthScale;
  double elapsed = 0;
  Duration clock() => Duration(microseconds: (elapsed * 1e6).round());

  /// The first frame of every window passed to [sound], in order.
  final List<int> windowStarts = [];

  /// The last window passed to [sound].
  Float32List? lastWindow;

  @override
  Future<Float32List> plan(Int64List ids, double lengthScale) async {
    this.ids = ids;
    this.lengthScale = lengthScale;
    return Float32List.fromList([
      for (var c = 0; c < KhmerVoiceModel.channels; c++)
        for (var f = 0; f < frames; f++) c * 10000.0 + f,
    ]);
  }

  @override
  Future<Float32List> sound(Float32List window) async {
    const w = KhmerVoiceModel.windowFrames;
    expect(window.length, KhmerVoiceModel.channels * w);
    elapsed += secondsPerWindow;
    lastWindow = window;
    final first = window[0].toInt();
    windowStarts.add(first);
    for (var c = 0; c < KhmerVoiceModel.channels; c += 50) {
      expect(window[c * w], c * 10000.0 + first); // rows cut at the same frame
    }
    // A short plan is zero-padded on the right; those frames give silence.
    final real = math.min(w, frames - first);
    return Float32List.fromList([
      for (var f = 0; f < w; f++)
        for (var i = 0; i < KhmerVoiceModel.samplesPerFrame; i++)
          f >= real
              ? 0
              : (first > 0 && f < reach) || (first + w < frames && f >= w - reach)
                  ? -1
                  : (first + f).toDouble(),
    ]);
  }
}

void main() {
  const tokens = {'@': 9, 'ក': 1, 'ខ': 2, ' ': 3};

  test('letters get blanks around them; word gaps and unknown letters are left out', () async {
    final model = FakeModel(10);
    await KhmerVoice(model, tokens).speak('ក ខx', 2).drain<void>();
    expect(model.ids, [9, 1, 9, 2, 9]);
    expect(model.lengthScale, 0.5);
  });

  test('nothing to say gives no sound', () async {
    expect(await KhmerVoice(FakeModel(10), tokens).speak(' x', 1).toList(), isEmpty);
  });

  test('the windows join up to the whole sentence', () async {
    for (final frames in [1, 40, 119, 120, 121, 150, 264, 517]) {
      final model = FakeModel(frames);
      final slices = await KhmerVoice(model, tokens).speak('ក', 1).toList();
      final all = [for (final s in slices) ...s.samples];
      expect(all.length, frames * KhmerVoiceModel.samplesPerFrame, reason: '$frames frames');
      for (var f = 0; f < frames; f++) {
        expect(all[f * KhmerVoiceModel.samplesPerFrame], f.toDouble(), reason: '$frames frames');
      }
      expect(slices.last.canStart, isTrue);
    }
  });

  test('every window is a fixed size and inner edges keep 12 frames of overlap', () async {
    for (final frames in [121, 150, 264, 517]) {
      final model = FakeModel(frames);
      await KhmerVoice(model, tokens).speak('ក', 1).drain<void>();
      final w = KhmerVoiceModel.windowFrames;
      expect(model.windowStarts, isNotEmpty);
      expect(model.windowStarts.first, 0);
      expect(model.windowStarts.last, frames - w); // the last window ends at the last frame
      for (var i = 1; i < model.windowStarts.length; i++) {
        final a = model.windowStarts[i - 1];
        final end = a + w >= frames ? frames : a + w - 12;
        final b = model.windowStarts[i];
        expect(b, math.min(end - 12, frames - w), reason: '$frames frames, window $i');
        expect(end - b, greaterThanOrEqualTo(12)); // the slice edge keeps its overlap
      }
    }
  });

  test('a plan shorter than a window is padded with zeros', () async {
    for (final frames in [1, 40, 119]) {
      final model = FakeModel(frames);
      final slices = await KhmerVoice(model, tokens).speak('ក', 1).toList();
      expect(slices, hasLength(1));
      expect(slices.single.samples, hasLength(frames * KhmerVoiceModel.samplesPerFrame));
      // The window itself is a full window, zero-padded on the right.
      const w = KhmerVoiceModel.windowFrames;
      final window = model.lastWindow!;
      expect(window, hasLength(KhmerVoiceModel.channels * w));
      for (var c = 0; c < KhmerVoiceModel.channels; c += 50) {
        expect(window.sublist(c * w + frames, c * w + w), List.filled(w - frames, 0));
      }
      expect(window[w - 1], 0); // the padding reaches the end of the window
    }
  });

  test('starting at canStart never runs out of sound', () async {
    const frameSeconds = KhmerVoiceModel.samplesPerFrame / KhmerVoiceModel.sampleRate;
    for (final speed in [0.3, 0.8, 1.0, 1.2]) {
      final model = FakeModel(430, secondsPerWindow: speed * KhmerVoiceModel.windowFrames * frameSeconds);
      double? playedFrom;
      var made = 0.0;
      await for (final slice in KhmerVoice(model, tokens, clock: model.clock).speak('ក', 1)) {
        if (playedFrom != null) {
          expect(model.elapsed - playedFrom, lessThanOrEqualTo(made), reason: 'gap at speed $speed');
        }
        made += slice.samples.length / KhmerVoiceModel.sampleRate;
        if (slice.canStart) playedFrom ??= model.elapsed;
      }
      final whole = 430 * frameSeconds * speed;
      printOnFailure('speed $speed: starts after $playedFrom s of $whole s');
      // A window costs as much as a whole window of sound, so at speed 1 the model
      // only catches up near the end; the start is still well inside the sentence.
      if (speed <= 1) expect(playedFrom, lessThan(0.65 * whole));
    }
  });

  test('canStart: a fast window starts at once, a slow one waits for the last window', () async {
    final fast = FakeModel(517, secondsPerWindow: 0.95);
    final first = await KhmerVoice(fast, tokens, clock: fast.clock).speak('ក', 1).first;
    expect(first.canStart, isTrue);

    final slow = FakeModel(517, secondsPerWindow: 1.4);
    final slices = await KhmerVoice(slow, tokens, clock: slow.clock).speak('ក', 1).toList();
    expect(slices.first.canStart, isFalse);
    expect(slices.last.canStart, isTrue);
  });

  test('tokens.txt can hold a space', () {
    expect(KhmerVoice.parseTokens('@ 9\nក 1\n  3\n'), {'@': 9, 'ក': 1, ' ': 3});
  });
}
