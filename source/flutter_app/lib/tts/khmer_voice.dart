import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';

/// A stretch of sound, and an estimate of how it goes on.
typedef SpeechSlice = ({
  Float32List samples,
  int sampleRate,

  /// True when everything still to come should arrive before the sound so far has
  /// been played, so playback can start without gaps.
  bool canStart,
});

/// The two halves of the Khmer voice model.
abstract class KhmerVoiceModel {
  /// Works out how the whole sentence will sound: [channels] rows of `frames` values.
  Future<Float32List> plan(Int64List ids, double lengthScale);

  /// Turns one window of [windowFrames] planned frames into [samplesPerFrame]
  /// samples each: [channels] * [windowFrames] values, row by row like [plan].
  Future<Float32List> sound(Float32List window);

  static const int channels = 192;
  static const int samplesPerFrame = 256;
  static const int sampleRate = 22050;
  static const int windowFrames = 120;
}

/// Speaks Khmer with a VITS voice whose second, slower half runs window by window.
///
/// The tablet needs about 0.65 s for each second of Khmer, so waiting for a whole
/// sentence would still be slow. Planning the sentence is quick; the sound is then made in
/// windows of [KhmerVoiceModel.windowFrames] frames, with 12 frames of overlap on
/// each inner side so the result is the same as making it in one go (checked in
/// tools/make_fast_sound.py).
class KhmerVoice {
  KhmerVoice(this._model, this._ids, {Duration Function()? clock})
      : _clock = clock ?? _stopwatchClock();

  final KhmerVoiceModel _model;
  final Map<String, int> _ids;
  final Duration Function() _clock;

  static const int overlap = 12;

  static Duration Function() _stopwatchClock() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  /// The letters of [text] as model input: a blank before, between and after them.
  /// Word gaps are left out: the voice was trained on Khmer written without them.
  Int64List letterIds(String text) {
    final blank = _ids['@']!;
    final ids = [blank];
    for (final rune in text.runes) {
      final letter = String.fromCharCode(rune);
      final id = _ids[letter];
      if (id == null || letter.trim().isEmpty) continue;
      ids
        ..add(id)
        ..add(blank);
    }
    return Int64List.fromList(ids);
  }

  Stream<SpeechSlice> speak(String text, double speed) async* {
    final ids = letterIds(text);
    if (ids.length < 2) return;
    final plan = await _model.plan(ids, 1 / speed);
    final frames = plan.length ~/ KhmerVoiceModel.channels;
    final started = _clock();
    var windows = 0; // every window costs the same
    for (var from = 0; from < frames;) {
      final to = _sliceEnd(from, frames);
      final a = _windowStart(from, frames);
      final sound = await _model.sound(_cut(plan, frames, a));
      windows++;
      const n = KhmerVoiceModel.samplesPerFrame;
      final seconds = (_clock() - started).inMicroseconds / 1e6;
      yield (
        samples: Float32List.sublistView(sound, (from - a) * n, (to - a) * n),
        sampleRate: KhmerVoiceModel.sampleRate,
        canStart: _keepsUp(to, frames, seconds / windows),
      );
      from = to;
    }
  }

  /// Where the window for a slice starting at [from] begins: 12 frames of overlap
  /// before it, moved back so the window always fits, and the last window ends
  /// exactly at the last frame.
  static int _windowStart(int from, int frames) {
    const w = KhmerVoiceModel.windowFrames;
    return math.min(math.max(from - overlap, 0), math.max(0, frames - w));
  }

  /// Where the slice starting at [from] ends: the window minus its 12 frames of
  /// overlap, or the last frame for the final slice.
  static int _sliceEnd(int from, int frames) {
    const w = KhmerVoiceModel.windowFrames;
    final a = _windowStart(from, frames);
    return a + w >= frames ? frames : a + w - overlap;
  }

  /// Whether the slices after [made] frames arrive before the sound runs out, when
  /// each window takes [secondsPerWindow].
  static bool _keepsUp(int made, int frames, double secondsPerWindow) {
    const frameSeconds = KhmerVoiceModel.samplesPerFrame / KhmerVoiceModel.sampleRate;
    var ahead = made * frameSeconds;
    for (var from = made; from < frames;) {
      final to = _sliceEnd(from, frames);
      ahead -= secondsPerWindow * 1.03; // some slack
      if (ahead < 0) return false;
      ahead += (to - from) * frameSeconds;
      from = to;
    }
    return true;
  }

  /// One window of [KhmerVoiceModel.windowFrames] frames starting at [a], row by
  /// row; zero-padded on the right when the plan is shorter than a window.
  static Float32List _cut(Float32List plan, int frames, int a) {
    const w = KhmerVoiceModel.windowFrames;
    final out = Float32List(KhmerVoiceModel.channels * w);
    final take = math.min(frames, a + w) - a;
    for (var c = 0; c < KhmerVoiceModel.channels; c++) {
      out.setRange(c * w, c * w + take, plan, c * frames + a);
    }
    return out;
  }

  /// Reads tokens.txt: one "letter id" per line; the letter itself can be a space.
  static Map<String, int> parseTokens(String text) {
    final ids = <String, int>{};
    for (final line in text.split('\n')) {
      final gap = line.trimRight().lastIndexOf(' ');
      if (gap < 1) continue;
      ids[line.substring(0, gap)] = int.parse(line.substring(gap + 1).trim());
    }
    return ids;
  }

  static Future<KhmerVoice> load({
    required String planPath,
    required String soundPath,
    required String tokensPath,
  }) async {
    final ids = parseTokens(await File(tokensPath).readAsString());
    return KhmerVoice(await _OnnxKhmerVoice.load(planPath, soundPath), ids);
  }
}

class _OnnxKhmerVoice implements KhmerVoiceModel {
  _OnnxKhmerVoice(this._plan, this._sound);

  final OrtSession _plan;
  final OrtSession _sound;

  static Future<_OnnxKhmerVoice> load(String planPath, String soundPath) async {
    final planOptions = OrtSessionOptions(intraOpNumThreads: 2, useArena: false);
    final plan = await OnnxRuntime().createSession(planPath, options: planOptions);
    try {
      // XNNPACK has its own threads; without this the two sets of threads fight
      // and it takes twice as long.
      final soundOptions = OrtSessionOptions(
        intraOpNumThreads: 6,
        useArena: false,
        providers: [OrtProvider.XNNPACK, OrtProvider.CPU],
        sessionConfigs: {'session.intra_op.allow_spinning': '0'},
      );
      return _OnnxKhmerVoice(plan, await OnnxRuntime().createSession(soundPath, options: soundOptions));
    } catch (_) {
      await plan.close();
      rethrow;
    }
  }

  @override
  Future<Float32List> plan(Int64List ids, double lengthScale) async => _run(_plan, 'z', {
        'x': await OrtValue.fromList(ids, [1, ids.length]),
        'x_lengths': await OrtValue.fromList(Int64List.fromList([ids.length]), [1]),
        'scales': await OrtValue.fromList(Float32List.fromList([0.667, lengthScale, 0.8]), [3]),
      });

  @override
  Future<Float32List> sound(Float32List window) async => _run(_sound, 'y', {
        'z': await OrtValue.fromList(
            window, [1, KhmerVoiceModel.channels, 1, KhmerVoiceModel.windowFrames]),
      });

  static Future<Float32List> _run(OrtSession session, String output, Map<String, OrtValue> inputs) async {
    Map<String, OrtValue> outputs = const {};
    try {
      outputs = await session.run(inputs);
      final flat = await outputs[output]!.asFlattenedList();
      if (flat is Float32List) return flat;
      final result = Float32List(flat.length);
      for (var i = 0; i < flat.length; i++) {
        result[i] = (flat[i] as num).toDouble();
      }
      return result;
    } finally {
      for (final value in [...inputs.values, ...outputs.values]) {
        await value.dispose();
      }
    }
  }
}
