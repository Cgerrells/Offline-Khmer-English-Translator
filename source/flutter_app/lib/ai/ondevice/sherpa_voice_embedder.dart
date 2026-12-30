import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart';

import 'isolate_worker.dart';
import 'renewing_model.dart';
import 'slow_cores.dart';
import 'speaker_matcher.dart';

/// [VoiceEmbedder] backed by sherpa-onnx's speaker embedding extractor
/// (a 3D-Speaker CAM++ model), running in its own isolate so the embedding
/// never blocks the UI thread.
///
/// Call [initBindings] once before [load]. [close] releases the native
/// extractor when the app is done with it.
class SherpaVoiceEmbedder implements VoiceEmbedder {
  SherpaVoiceEmbedder._(this._worker);

  /// Loads the extractor in a background isolate; throws when that fails.
  ///
  /// With [slowCores] the model stays on the tablet's slow cores: slower, but
  /// it takes nothing from the models that a sentence is waiting for.
  static Future<SherpaVoiceEmbedder> load({
    required String modelPath,
    int numThreads = 2,
    bool slowCores = false,
  }) async =>
      SherpaVoiceEmbedder._(await IsolateWorker.start(
        _setup,
        (modelPath: modelPath, numThreads: numThreads, slowCores: slowCores),
      ));

  final IsolateWorker _worker;

  @override
  Future<Float32List> embed(Float32List samples) async {
    final answer = await _worker.request('embed', samples);
    _renew();
    return answer as Float32List;
  }

  /// Releases the native extractor.
  void close() => _worker.request('close', _renewSamples).ignore();

  /// Asks the worker to renew its model after an answer. The answer never
  /// waits for this, and a failed renewal is ignored: the next use retries.
  void _renew() => _worker.request('renew', _renewSamples).ignore();

  static WorkerHandler _setup(Object args) {
    final (modelPath: modelPath, numThreads: numThreads, slowCores: slowCores) =
        args as ({String modelPath, int numThreads, bool slowCores});
    initBindings();
    // The model's threads take over the mask of the thread that creates
    // them, so the model is both created and run with the slow cores' mask.
    final mask = slowCores ? readSlowCoreMask() : 0;
    final threads = _coreCount(mask) >= 4 ? 4 : numThreads;
    final extractor = RenewingModel(
      () => onSlowCores(mask, () => SpeakerEmbeddingExtractor(
            config: SpeakerEmbeddingExtractorConfig(
              model: modelPath,
              numThreads: threads,
            ),
          )),
      (extractor) => extractor.free(),
    );
    return (op, samples) {
      if (op == 'renew') {
        onSlowCores(mask, extractor.renewIfDue);
        return null;
      }
      if (op == 'close') {
        extractor.close();
        return null;
      }
      return onSlowCores(mask, () {
        final model = extractor.use();
        final stream = model.createStream();
        try {
          stream.acceptWaveform(samples: samples, sampleRate: 16000);
          stream.inputFinished();
          // Not enough audio gives an empty vector, which matches nobody.
          if (!model.isReady(stream)) return Float32List(0);
          return model.compute(stream);
        } finally {
          stream.free();
        }
      });
    };
  }

  /// How many bits [mask] has set.
  static int _coreCount(int mask) {
    var count = 0;
    while (mask != 0) {
      count += mask & 1;
      mask >>= 1;
    }
    return count;
  }

  /// The 'renew' and 'close' ops ignore their samples; one shared empty list
  /// keeps the transfer cheap.
  static final Float32List _renewSamples = Float32List(0);
}