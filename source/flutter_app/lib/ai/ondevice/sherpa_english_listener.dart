import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart';

import 'english_listener.dart';
import 'isolate_worker.dart';
import 'renewing_model.dart';

/// Model files for [SherpaEnglishListener].
typedef EnglishFiles = ({
  String langEncoder,
  String langDecoder,
  String model,
  String tokens,
});

/// [EnglishListener] using Whisper tiny and NVIDIA Parakeet. Whisper tiny
/// decides the language because it mistook the least Khmer for English.
/// Parakeet writes the English down: on 50 real recordings it was about three
/// times as fast as Whisper base with fewer wrong words (11% against 12%, and
/// 20% against 31% with added noise).
class SherpaEnglishListener implements EnglishListener {
  SherpaEnglishListener._(this._worker);

  /// Loads both models in a background isolate; throws when that fails.
  static Future<SherpaEnglishListener> load(EnglishFiles files) async =>
      SherpaEnglishListener._(await IsolateWorker.start(_setup, files));

  final IsolateWorker _worker;

  /// The first 4 seconds settle the language as well as the whole piece does,
  /// in less than half the time.
  static const int _languageSamples = 4 * 16000;

  @override
  Future<bool> isEnglish(Float32List samples) async {
    final answer = await _worker.request(
      'lang',
      samples.length > _languageSamples
          ? Float32List.sublistView(samples, 0, _languageSamples)
          : samples,
    );
    _renew();
    return answer == 'en';
  }

  @override
  Future<String> transcribe(Float32List samples) async {
    final answer = await _worker.request('text', samples);
    _renew();
    return answer as String;
  }

  /// Asks the worker to renew its models after an answer. The answer never
  /// waits for this, and a failed renewal is ignored: the next use retries.
  void _renew() => _worker.request('renew', _renewSamples).ignore();

  static WorkerHandler _setup(Object args) {
    final files = args as EnglishFiles;
    initBindings();
    final language = RenewingModel(
      () => SpokenLanguageIdentification(SpokenLanguageIdentificationConfig(
        whisper: SpokenLanguageIdentificationWhisperConfig(
          encoder: files.langEncoder,
          decoder: files.langDecoder,
        ),
        numThreads: 4,
      )),
      (model) => model.free(),
    );
    final recognizer = RenewingModel(
      () => OfflineRecognizer(OfflineRecognizerConfig(
        model: OfflineModelConfig(
          nemoCtc: OfflineNemoEncDecCtcModelConfig(model: files.model),
          tokens: files.tokens,
          numThreads: 4,
          debug: false,
        ),
      )),
      (model) => model.free(),
    );
    return (op, samples) {
      if (op == 'renew') {
        language.renewIfDue();
        recognizer.renewIfDue();
        return null;
      }
      if (op == 'lang') {
        final model = language.use();
        final stream = model.createStream();
        try {
          stream.acceptWaveform(samples: samples, sampleRate: 16000);
          return model.compute(stream).lang;
        } finally {
          stream.free();
        }
      }
      final model = recognizer.use();
      final stream = model.createStream();
      try {
        stream.acceptWaveform(samples: samples, sampleRate: 16000);
        model.decode(stream);
        return model.getResult(stream).text;
      } finally {
        stream.free();
      }
    };
  }

  /// The 'renew' op ignores its samples; one shared empty list keeps the
  /// transfer cheap.
  static final Float32List _renewSamples = Float32List(0);
}