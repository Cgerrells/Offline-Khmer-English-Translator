import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart';

import 'voice_detector.dart';

/// [VoiceDetector] backed by sherpa-onnx's Silero VAD.
///
/// Call `initBindings` once before constructing this. [close] releases the
/// native detector when the app is done with it.
class SherpaVoiceDetector implements VoiceDetector {
  SherpaVoiceDetector({required String modelPath})
      : _vad = VoiceActivityDetector(
          config: VadModelConfig(
            sileroVad: SileroVadModelConfig(
              model: modelPath,
              threshold: 0.5,
              minSpeechDuration: 0.15,
              minSilenceDuration: 0.1,
            ),
            sampleRate: 16000,
            numThreads: 1,
            debug: false,
          ),
          bufferSizeInSeconds: 25,
        );

  /// Silero's window length at 16 kHz.
  static const int _window = 512;

  final VoiceActivityDetector _vad;

  @override
  bool hasVoice(Float32List samples) {
    if (samples.isEmpty) return false;
    var loudest = 0.0;
    for (final v in samples) {
      final a = v.abs();
      if (a > loudest) loudest = a;
    }
    if (loudest == 0) return false; // digital silence

    // A copy scaled so the loudest sample is 0.5: the caller's list is
    // never changed.
    final scale = 0.5 / loudest;
    final scaled = Float32List(samples.length);
    for (var i = 0; i < samples.length; i++) {
      scaled[i] = samples[i] * scale;
    }

    _vad.reset();
    for (var i = 0; i + _window <= scaled.length; i += _window) {
      _vad.acceptWaveform(Float32List.sublistView(scaled, i, i + _window));
      if (_vad.isDetected()) {
        // Drop the queued segments so the next clip starts clean.
        while (!_vad.isEmpty()) {
          _vad.pop();
        }
        return true;
      }
    }
    return false;
  }

  /// Releases the native detector.
  void close() => _vad.free();
}