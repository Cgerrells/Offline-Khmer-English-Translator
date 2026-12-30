import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:record/record.dart';

import 'audio_chunk.dart';
import 'pcm16_decoder.dart';
import 'vad.dart';

/// Captures the device's built-in/default microphone as 16 kHz mono PCM16, runs the
/// [Vad] and delivers one [AudioChunk] per utterance on [chunks].
///
/// All streams are broadcast and deliver on the main isolate.
class CaptureService {
  CaptureService({AudioRecorder? recorder}) : _recorderOverride = recorder;

  static const int sampleRate = 16000;
  static const Duration _levelInterval = Duration(milliseconds: 66); // ~15 Hz

  final AudioRecorder? _recorderOverride;
  AudioRecorder? _recorder;
  AudioRecorder get _rec => _recorder ??= _recorderOverride ?? AudioRecorder();

  late final Vad _vad = Vad(sampleRate: sampleRate)
    ..onEarlyChunk = _onEarlyChunk
    ..onEarlyCancelled = _onEarlyCancelled;
  final _chunks = StreamController<AudioChunk>.broadcast();
  final _earlyChunks = StreamController<AudioChunk>.broadcast();
  final _earlyCancelled = StreamController<void>.broadcast();
  final _levels = StreamController<double>.broadcast();
  final _speech = StreamController<bool>.broadcast();
  final _errors = StreamController<Object>.broadcast();

  StreamSubscription<Uint8List>? _streamSub;
  StreamSubscription<RecordState>? _stateSub;

  bool _running = false;
  bool _disposed = false;
  bool _paused = false;
  bool _lastSpeaking = false;
  DateTime _lastLevelAt = DateTime.fromMillisecondsSinceEpoch(0);
  final Pcm16Decoder _decoder = Pcm16Decoder(outputRate: sampleRate);

  /// One chunk per finished utterance.
  Stream<AudioChunk> get chunks => _chunks.stream;

  /// The chunk a finished utterance will end with, handed out ~240 ms into the end
  /// silence so work can start early. Not the final chunk: it may be followed by
  /// [earlyCancelled] if speech resumes.
  Stream<AudioChunk> get earlyChunks => _earlyChunks.stream;

  /// Fires when an [earlyChunks] chunk is no longer final (speech resumed, the
  /// utterance was cleared or split at the maximum length).
  Stream<void> get earlyCancelled => _earlyCancelled.stream;

  /// Meter level 0..1 (~15 Hz while running; 0 when paused/stopped).
  Stream<double> get levels => _levels.stream;

  /// true while the VAD thinks someone is talking.
  Stream<bool> get speechActivity => _speech.stream;

  /// Capture failures (e.g. the platform ended the stream on its own). After an error
  /// here [isRunning] is false. Extra to the SPEC; optional to listen to.
  Stream<Object> get errors => _errors.stream;

  /// 0..1, higher = triggers on quieter speech.
  double get sensitivity => _vad.sensitivity;
  set sensitivity(double value) => _vad.sensitivity = value;

  /// When true, incoming audio is discarded and the VAD's in-progress utterance dropped
  /// (used while our own TTS plays through the loudspeaker).
  bool get paused => _paused;
  set paused(bool value) {
    if (value == _paused) return;
    _paused = value;
    if (value) {
      _vad.reset();
      _decoder.resetFilter();
      _publishSpeaking();
      _emitLevel(0, force: true);
    }
  }

  bool get isRunning => _running;

  /// Checks microphone permission, requesting it if needed.
  Future<bool> hasPermission() async {
    try {
      return await _rec.hasPermission();
    } catch (_) {
      return false;
    }
  }

  Future<void> start() async {
    if (_running || _disposed) return;
    final rec = _rec;

    _vad.resetAll();
    _decoder.reset();
    _lastSpeaking = false;

    await rec.setOnConfigChanged((config) {
      // The platform adjusted the format (rare: e.g. a device without 16 kHz mono).
      _decoder.configure(sampleRate: config.sampleRate, channels: config.numChannels);
    });

    final config = RecordConfig(
      encoder: AudioEncoder.pcm16bits,
      sampleRate: sampleRate,
      numChannels: 1,
      device: await _builtInMic(rec),
      // Far-field conversation: let AGC lift quiet/distant voices; no echo cancel or
      // noise suppression (they damage distant speech and the on-device models handle noise well).
      autoGain: true,
      echoCancel: false,
      noiseSuppress: false,
      androidConfig: const AndroidRecordConfig(
        // VOICE_RECOGNITION: tuned for speech recognition (flat response, no call-style
        // processing) and never routes via Bluetooth SCO by itself.
        audioSource: AndroidAudioSource.voiceRecognition,
        // Don't open a Bluetooth SCO link: earbuds stay in high-quality A2DP output and
        // input stays on the phone's own mic.
        manageBluetooth: false,
        speakerphone: false,
        audioManagerMode: AudioManagerMode.modeNormal,
      ),
      // Phone call / other app grabbing the mic: pause and resume automatically.
      audioInterruption: AudioInterruptionMode.pauseResume,
      // If the input device disappears, keep going on the new default.
      audioRouteChange: AudioRouteChangeMode.follow,
    );

    final stream = await rec.startStream(config);
    _running = true;
    _got = _gotPaused = _clips = 0;
    _loudest = 0;

    _stateSub = rec.onStateChanged().listen((state) {
      // Interrupted (call, other app): finish whatever we have rather than glue the
      // audio before and after the interruption together.
      if (state == RecordState.pause) _flushInto(DateTime.now());
    });

    _streamSub = stream.listen(
      _onBytes,
      onError: (Object e, StackTrace st) {
        if (!_errors.isClosed) _errors.add(e);
      },
      onDone: () {
        // The platform ended capture on its own (error / route stop).
        if (_running) {
          _running = false;
          _flushInto(DateTime.now());
          _stateSub?.cancel();
          _stateSub = null;
          _streamSub = null;
          if (!_errors.isClosed) _errors.add(StateError('Microphone capture ended'));
        }
      },
    );
  }

  /// Stops capture and emits the in-progress utterance (if long enough) on [chunks].
  Future<void> stop() async {
    if (!_running) return;
    _running = false;
    try {
      await _recorder?.stop();
    } catch (_) {}
    await _stateSub?.cancel();
    _stateSub = null;
    await _streamSub?.cancel();
    _streamSub = null;
    _flushInto(DateTime.now());
    debugPrint('KT-MIC sound ${(_got / sampleRate).toStringAsFixed(1)}s | '
        'while paused ${(_gotPaused / sampleRate).toStringAsFixed(1)}s | '
        'loudest ${_loudest.toStringAsFixed(2)} | clips $_clips | too short ${_vad.droppedShort}');
  }

  Future<void> dispose() async {
    if (_disposed) return;
    await stop();
    _disposed = true;
    try {
      await _recorder?.dispose();
    } catch (_) {}
    await _chunks.close();
    await _earlyChunks.close();
    await _earlyCancelled.close();
    await _levels.close();
    await _speech.close();
    await _errors.close();
  }

  // MARK: - Internals

  /// Pins the phone's built-in mic on Android, so a wired/USB/BT headset mic is never used.
  /// Elsewhere (Windows) uses the system default input.
  Future<InputDevice?> _builtInMic(AudioRecorder rec) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
    try {
      final devices = await rec.listInputDevices();
      for (final d in devices) {
        if (d.type == InputDeviceType.builtIn) return d;
      }
    } catch (_) {}
    return null;
  }

  // Temporary: how much sound arrived since [start] and what became of it (never words).
  int _got = 0;
  int _gotPaused = 0;
  int _clips = 0;
  double _loudest = 0;

  void _onBytes(Uint8List bytes) {
    final samples = _decoder.convert(bytes);
    _got += samples.length;
    if (_paused) _gotPaused += samples.length;
    if (_paused || samples.isEmpty) return; // decoded anyway to keep byte alignment
    final now = DateTime.now();
    for (final chunk in _vad.add(samples, now)) {
      _clips++;
      if (!_chunks.isClosed) _chunks.add(chunk);
    }
    if (_vad.level > _loudest) _loudest = _vad.level;
    _publishSpeaking();
    _emitLevel(_vad.level, now: now);
  }

  void _flushInto(DateTime now) {
    final chunk = _vad.flush(now);
    if (chunk != null) _clips++;
    if (chunk != null && !_chunks.isClosed) _chunks.add(chunk);
    _decoder.resetFilter();
    _publishSpeaking();
    _emitLevel(0, force: true);
  }

  void _onEarlyChunk(AudioChunk chunk) {
    if (!_earlyChunks.isClosed) _earlyChunks.add(chunk);
  }

  void _onEarlyCancelled() {
    if (!_earlyCancelled.isClosed) _earlyCancelled.add(null);
  }

  void _publishSpeaking() {
    final speaking = _vad.isSpeaking;
    if (speaking == _lastSpeaking) return;
    _lastSpeaking = speaking;
    if (!_speech.isClosed) _speech.add(speaking);
  }

  void _emitLevel(double level, {DateTime? now, bool force = false}) {
    final t = now ?? DateTime.now();
    if (!force && t.difference(_lastLevelAt) < _levelInterval) return;
    _lastLevelAt = t;
    if (!_levels.isClosed) _levels.add(level);
  }
}
