// Pure Dart voice-activity detector.
// No Flutter imports so it can be unit-tested in isolation.

import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import 'audio_chunk.dart';

/// Splits a live mono 16-bit PCM stream into utterances.
///
/// Algorithm:
/// * 30 ms frames; the first 300 ms calibrate: no speech can start and frames go
///   to the pre-roll.
/// * Every frame updates a smoothed level (`smoothed = first frame ? rms :
///   0.7 * smoothed + 0.3 * rms`, calibration frames included). 667 smoothed
///   values (20 s) are kept in the history. Not in an utterance, the noise floor
///   is the minimum smoothed level of the last 133 frames (4 s), clamped to a
///   minimum of [_minFloor]. When an utterance starts, that floor is held: while
///   in an utterance the floor may fall (if quieter frames appear in the last
///   4 s) but never rise, so a speaker who talks for more than 4 s without
///   pausing is not absorbed into the floor. When an utterance is split at the
///   20 s maximum length, the held floor is re-seeded from the minimum of all
///   667 history values: steady noise then ends after that cut, while real
///   speech has dips somewhere within 20 s.
/// * Start threshold (not in an utterance): `max(floor * (4.5 - 2.5 * s), 40 + 160 * (1 - s))`.
/// * Continue threshold (while in an utterance): `max(floor * (1 + (4.5 - 2.5 * s - 1) * 0.5),
///   (40 + 160 * (1 - s)) * 0.6)` — easier to stay in an utterance than to start one.
/// * An utterance starts after 3 consecutive speech frames, with ~300 ms pre-roll,
///   and ends after ~700 ms of silence (keeping a ~240 ms tail).
/// * At 20 s it is cut at the quietest frame in the last ~2 s; the rest carries over.
/// * Utterances with < 8 frames (~0.24 s) of speech are dropped and counted in
///   [droppedShort].
class Vad {
  Vad({double sensitivity = 0.5, this.sampleRate = 16000})
      : _sensitivity = _clamp01(sensitivity),
        frameSize = (sampleRate * 0.03).round();

  /// Input sample rate (samples must be mono at this rate).
  final int sampleRate;

  /// Samples per 30 ms frame (480 @ 16 kHz).
  final int frameSize;

  // Constants (frames of 30 ms).
  static const int _startFrames = 3;
  static const int _preRollFrames = 10;
  static const int _endSilenceFrames = 24;
  static const int _earlyFrames = 8;
  static const int _tailKeepFrames = 8;
  static const int _maxFrames = 667;
  static const int _cutSearchFrames = 67;
  static const int _minSpeechFrames = 8;
  static const int _calibrationFrames = 10;
  static const int _levelEveryFrames = 2;
  static const int _floorHistoryFrames = 133; // 4 s of smoothed levels
  static const int _floorHistoryMax = 667; // 20 s of smoothed levels
  static const double _initialFloor = 150;
  static const double _minFloor = 20;

  int get _minFlushSamples => sampleRate ~/ 2;

  double _sensitivity;

  /// 0..1, default 0.5. Higher = triggers on quieter speech.
  double get sensitivity => _sensitivity;
  set sensitivity(double value) => _sensitivity = _clamp01(value);

  // Frame assembly.
  final _Int16Buffer _pending = _Int16Buffer();

  // VAD state.
  double _noiseFloor = _initialFloor;
  double _heldFloor = 0; // floor held while in an utterance; may fall, never rise
  double _smoothed = 0;
  bool _haveSmoothed = false;
  final Queue<double> _floorHistory = Queue<double>();
  int _droppedShort = 0;
  int _calibrationLeft = _calibrationFrames;
  int _consecutiveSpeech = 0;
  final List<_Frame> _preRoll = [];

  bool _inUtterance = false;
  final _Int16Buffer _uttSamples = _Int16Buffer();
  final List<double> _uttRms = [];
  final List<bool> _uttSpeech = [];
  DateTime _uttStart = DateTime.fromMillisecondsSinceEpoch(0);
  int _silenceRun = 0;

  double _levelPeak = 0;
  int _levelCount = 0;
  double _level = 0;

  /// Current meter level 0..1 (peak RMS of recent frames mapped from -60..0 dBFS),
  /// updated every 2 frames (~16 Hz).
  double get level => _level;

  /// True while an utterance is in progress.
  bool get isSpeaking => _inUtterance;

  /// Current adaptive noise floor (RMS, Int16 units). Exposed for diagnostics/tests.
  double get noiseFloor => _noiseFloor;

  /// Number of utterances thrown away because they had fewer than the minimum
  /// number of speech frames. Zeroed by [resetAll].
  int get droppedShort => _droppedShort;

  /// Called ~240 ms into a pause with the chunk the utterance will end with (same trim,
  /// tail and start time as the final chunk), so work can start before the full end
  /// silence is reached. Does not change any state.
  void Function(AudioChunk chunk)? onEarlyChunk;

  /// Called once when an early chunk handed out via [onEarlyChunk] is no longer final:
  /// speech resumed, the utterance was cleared (reset / resetAll / flush) or split at the
  /// maximum length. Not called when the utterance ends normally.
  void Function()? onEarlyCancelled;

  bool _earlyOutstanding = false;

  /// Feeds raw mono samples that ended at wall-clock time [now]; returns any finished
  /// utterances (usually zero or one).
  List<AudioChunk> add(Int16List samples, DateTime now) {
    final out = <AudioChunk>[];
    if (samples.isEmpty) return out;
    _pending.addAll(samples);

    final n = frameSize;
    final total = _pending.length;
    var offset = 0;
    while (total - offset >= n) {
      final frame = Int16List.sublistView(_pending.data, offset, offset + n);
      offset += n;
      // Wall-clock time at the end of this frame: the samples still behind it end at `now`.
      final frameEnd = now.subtract(_samplesToDuration(total - offset));
      _handleFrame(frame, frameEnd, out);
    }
    if (offset > 0) _pending.removeFirst(offset);
    return out;
  }

  /// Ends the stream (stop / interruption): returns the in-progress utterance if it is at
  /// least 0.5 s long with at least ~0.4 s of speech. Also clears partial-frame state.
  AudioChunk? flush(DateTime now) {
    AudioChunk? chunk;
    if (_inUtterance) {
      if (_uttSamples.length >= _minFlushSamples) {
        chunk = _makeChunk(
          _uttSamples.toInt16List(),
          _countTrue(_uttSpeech, 0, _uttSpeech.length),
          _uttStart,
        );
      }
      _clearUtterance();
    }
    _pending.clear();
    _preRoll.clear();
    _consecutiveSpeech = 0;
    _resetLevel();
    return chunk;
  }

  /// Drops in-progress audio without emitting it (used while paused, e.g. during our own
  /// TTS). The calibrated noise floor is kept.
  void reset() {
    _clearUtterance();
    _pending.clear();
    _preRoll.clear();
    _consecutiveSpeech = 0;
    _resetLevel();
  }

  /// Full reset, including noise-floor calibration (as at the start of capture).
  void resetAll() {
    reset();
    _noiseFloor = _initialFloor;
    _smoothed = 0;
    _haveSmoothed = false;
    _floorHistory.clear();
    _droppedShort = 0;
    _calibrationLeft = _calibrationFrames;
  }

  // MARK: - Frame processing

  void _handleFrame(Int16List frame, DateTime frameEnd, List<AudioChunk> out) {
    final rms = _rms(frame);

    _levelPeak = math.max(_levelPeak, rms);
    _levelCount += 1;
    if (_levelCount >= _levelEveryFrames) {
      _level = _meterLevel(_levelPeak);
      _levelPeak = 0;
      _levelCount = 0;
    }

    if (_calibrationLeft > 0) {
      // Calibration: no speech can start; frames go to the pre-roll. The smoothed
      // level is still updated (and remembered) so the floor is ready when
      // calibration ends.
      _updateSmoothed(rms);
      _calibrationLeft -= 1;
      _pushPreRoll(frame, rms, false);
      return;
    }

    final s = _sensitivity;
    final factor = 4.5 - 2.5 * s;
    // Absolute floor kept low: Android VOICE_RECOGNITION and many PC mics record quietly
    // (speech 1–2 m away can be ~-48 dBFS). The noise-floor ratio above guards against noise.
    final absoluteMin = 40 + 160 * (1 - s);
    // Easier to stay in an utterance than to start one, so dips inside speech do not
    // end it prematurely.
    final threshold = _inUtterance
        ? math.max(_noiseFloor * (1 + (factor - 1) * 0.5), absoluteMin * 0.6)
        : math.max(_noiseFloor * factor, absoluteMin);
    final isSpeech = rms > threshold;
    _updateSmoothed(rms);

    if (_inUtterance) {
      if (isSpeech && _earlyOutstanding) {
        // Speech resumed before the pause ended: the early chunk is not final.
        _earlyOutstanding = false;
        onEarlyCancelled?.call();
      }
      _uttSamples.addAll(frame);
      _uttRms.add(rms);
      _uttSpeech.add(isSpeech);
      _silenceRun = isSpeech ? 0 : _silenceRun + 1;

      if (_silenceRun >= _endSilenceFrames) {
        _finishUtterance(out);
      } else if (_uttRms.length >= _maxFrames) {
        _splitLongUtterance(out);
      } else if (_silenceRun == _earlyFrames) {
        _maybeEmitEarlyChunk();
      }
    } else {
      _pushPreRoll(frame, rms, isSpeech);
      _consecutiveSpeech = isSpeech ? _consecutiveSpeech + 1 : 0;
      if (_consecutiveSpeech >= _startFrames) {
        _beginUtterance(frameEnd);
      }
    }
  }

  /// Updates the smoothed level and recomputes the noise floor as the minimum
  /// smoothed level of the last [_floorHistoryFrames] frames. Called for every
  /// frame, including calibration frames.
  void _updateSmoothed(double rms) {
    _smoothed = _haveSmoothed ? 0.7 * _smoothed + 0.3 * rms : rms;
    _haveSmoothed = true;
    _floorHistory.addLast(_smoothed);
    if (_floorHistory.length > _floorHistoryMax) {
      _floorHistory.removeFirst();
    }
    final recent = math.min(_floorHistory.length, _floorHistoryFrames);
    var minRecent = double.infinity;
    for (final v in _floorHistory.skip(_floorHistory.length - recent)) {
      if (v < minRecent) minRecent = v;
    }
    if (_inUtterance) {
      // Hold the floor: it may fall but never rise while the utterance is on.
      if (minRecent < _heldFloor) _heldFloor = minRecent;
      _noiseFloor = math.max(_minFloor, _heldFloor);
    } else {
      _noiseFloor = math.max(_minFloor, minRecent);
    }
  }

  void _pushPreRoll(Int16List frame, double rms, bool speech) {
    // Copy: `frame` is a view into the pending buffer, which is reused.
    _preRoll.add(_Frame(Int16List.fromList(frame), rms, speech));
    const capacity = _preRollFrames + _startFrames;
    if (_preRoll.length > capacity) {
      _preRoll.removeRange(0, _preRoll.length - capacity);
    }
  }

  void _beginUtterance(DateTime frameEnd) {
    _inUtterance = true;
    _heldFloor = _noiseFloor;
    _uttSamples.clear();
    _uttRms.clear();
    _uttSpeech.clear();
    for (final f in _preRoll) {
      _uttSamples.addAll(f.samples);
      _uttRms.add(f.rms);
      _uttSpeech.add(f.speech);
    }
    _uttStart = frameEnd.subtract(_samplesToDuration(_uttSamples.length));
    _silenceRun = 0;
    _earlyOutstanding = false;
    _preRoll.clear();
    _consecutiveSpeech = 0;
  }

  /// Number of trailing frames that [_finishUtterance] would trim (keeps a ~240 ms tail).
  int _trimFrames() =>
      math.min(_uttRms.length, math.max(0, _silenceRun - _tailKeepFrames));

  /// The chunk [_finishUtterance] would emit for the current utterance, without
  /// changing any state. Returns null (and does not count a drop) when it would be
  /// dropped as too short.
  AudioChunk? _previewChunk() {
    final trim = _trimFrames();
    final keepSamples = math.max(0, _uttSamples.length - trim * frameSize);
    final keepFrames = math.max(0, _uttSpeech.length - trim);
    if (keepSamples <= 0) return null;
    final samples =
        Int16List.fromList(Int16List.sublistView(_uttSamples.data, 0, keepSamples));
    final speech = _countTrue(_uttSpeech, 0, keepFrames);
    if (speech < _minSpeechFrames) return null;
    return AudioChunk(samples: samples, startedAt: _uttStart, sampleRate: sampleRate);
  }

  /// Hands out the chunk the utterance will end with [_earlyFrames] (240 ms) into a
  /// pause, so listeners can start work before the full end silence is reached.
  void _maybeEmitEarlyChunk() {
    final cb = onEarlyChunk;
    if (cb == null) return;
    final chunk = _previewChunk();
    if (chunk == null) return; // would be dropped as too short: say nothing
    _earlyOutstanding = true;
    cb(chunk);
  }

  /// Calls [onEarlyCancelled] once if an early chunk is outstanding.
  void _cancelEarlyIfOutstanding() {
    if (!_earlyOutstanding) return;
    _earlyOutstanding = false;
    onEarlyCancelled?.call();
  }

  void _finishUtterance(List<AudioChunk> out) {
    _earlyOutstanding = false; // a normal end: the early chunk was right
    final trim = _trimFrames();
    if (trim > 0) {
      _uttSamples.removeLast(math.min(_uttSamples.length, trim * frameSize));
      _uttRms.removeRange(_uttRms.length - trim, _uttRms.length);
      _uttSpeech.removeRange(_uttSpeech.length - trim, _uttSpeech.length);
    }
    final chunk = _makeChunk(
      _uttSamples.toInt16List(),
      _countTrue(_uttSpeech, 0, _uttSpeech.length),
      _uttStart,
    );
    if (chunk != null) out.add(chunk);
    _clearUtterance();
  }

  void _splitLongUtterance(List<AudioChunk> out) {
    final count = _uttRms.length;
    if (count == 0) return;
    final windowStart = math.max(0, count - _cutSearchFrames);
    var cut = count - 1;
    var quietest = double.infinity;
    for (var i = windowStart; i < count; i++) {
      if (_uttRms[i] < quietest) {
        quietest = _uttRms[i];
        cut = i;
      }
    }

    final headFrames = cut + 1; // the quietest frame ends the head chunk
    final headSampleCount = math.min(_uttSamples.length, headFrames * frameSize);
    final head = Int16List.fromList(
        Int16List.sublistView(_uttSamples.data, 0, headSampleCount));
    final headSpeech = _countTrue(_uttSpeech, 0, headFrames);
    final chunk = _makeChunk(head, headSpeech, _uttStart);
    if (chunk != null) out.add(chunk);

    _uttSamples.removeFirst(headSampleCount);
    _uttRms.removeRange(0, headFrames);
    _uttSpeech.removeRange(0, headFrames);
    _uttStart = _uttStart.add(_samplesToDuration(headSampleCount));
    _cancelEarlyIfOutstanding(); // the head chunk ended; any early chunk is stale
    var trailing = 0;
    for (var i = _uttSpeech.length - 1; i >= 0; i--) {
      if (_uttSpeech[i]) break;
      trailing += 1;
    }
    _silenceRun = trailing;
    // The head chunk ended at the quietest frame of the last ~2 s; forget the
    // history frames before it so the history matches the carried-over audio.
    for (var i = 0; i < headFrames && _floorHistory.isNotEmpty; i++) {
      _floorHistory.removeFirst();
    }
    // Re-seed the held floor from all the (now carried-over) history: steady
    // noise then ends after this cut; real speech has dips somewhere in 20 s.
    var minAll = double.infinity;
    for (final v in _floorHistory) {
      if (v < minAll) minAll = v;
    }
    _heldFloor = minAll;
  }

  AudioChunk? _makeChunk(Int16List samples, int speechFrames, DateTime start) {
    if (speechFrames < _minSpeechFrames || samples.isEmpty) {
      _droppedShort += 1;
      return null;
    }
    return AudioChunk(samples: samples, startedAt: start, sampleRate: sampleRate);
  }

  void _clearUtterance() {
    _cancelEarlyIfOutstanding();
    _inUtterance = false;
    _heldFloor = 0;
    _uttSamples.clear();
    _uttRms.clear();
    _uttSpeech.clear();
    _silenceRun = 0;
  }

  void _resetLevel() {
    _levelPeak = 0;
    _levelCount = 0;
    _level = 0;
  }

  Duration _samplesToDuration(int samples) =>
      Duration(microseconds: (samples * 1000000) ~/ sampleRate);

  // MARK: - Math

  static double _clamp01(double v) => v.isNaN ? 0.5 : v.clamp(0.0, 1.0);

  static int _countTrue(List<bool> flags, int from, int to) {
    var c = 0;
    for (var i = from; i < to; i++) {
      if (flags[i]) c++;
    }
    return c;
  }

  static double _rms(Int16List frame) {
    if (frame.isEmpty) return 0;
    var sum = 0.0;
    for (final v in frame) {
      sum += v * v;
    }
    return math.sqrt(sum / frame.length);
  }

  /// RMS (Int16 units) → 0..1 on a -60..0 dBFS scale.
  static double _meterLevel(double rms) {
    final db = 20 * math.log(math.max(rms, 1) / 32768) / math.ln10;
    return ((db + 60) / 60).clamp(0.0, 1.0);
  }
}

class _Frame {
  _Frame(this.samples, this.rms, this.speech);
  final Int16List samples;
  final double rms;
  final bool speech;
}

/// Minimal growable Int16 buffer (avoids boxing ints in a `List<int>`).
class _Int16Buffer {
  Int16List _data = Int16List(4096);
  int _length = 0;

  int get length => _length;

  /// Backing store; only the first [length] elements are valid.
  Int16List get data => _data;

  void addAll(Int16List values) {
    final needed = _length + values.length;
    if (needed > _data.length) {
      var cap = _data.length * 2;
      while (cap < needed) {
        cap *= 2;
      }
      final grown = Int16List(cap);
      grown.setRange(0, _length, _data);
      _data = grown;
    }
    _data.setRange(_length, needed, values);
    _length = needed;
  }

  void removeFirst(int count) {
    if (count <= 0) return;
    if (count >= _length) {
      _length = 0;
      return;
    }
    _data.setRange(0, _length - count, _data, count);
    _length -= count;
  }

  void removeLast(int count) {
    _length = math.max(0, _length - count);
  }

  void clear() => _length = 0;

  Int16List toInt16List() => Int16List.fromList(Int16List.sublistView(_data, 0, _length));
}
