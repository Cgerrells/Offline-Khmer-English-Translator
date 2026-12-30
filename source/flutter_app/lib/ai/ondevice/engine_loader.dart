import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:sherpa_onnx/sherpa_onnx.dart';

import 'english_listener.dart';
import 'english_words.dart';
import 'hymt_native.dart';
import 'hymt_translator.dart';
import 'krama_asr.dart';
import 'model_store.dart';
import 'nllb_tokenizer.dart';
import 'nllb_translator.dart';
import 'on_device_service.dart';
import 'onnx_models.dart';
import 'overlap_splitter.dart';
import 'sherpa_voice_embedder.dart';
import 'slow_cores.dart';
import 'sherpa_voice_detector.dart';
import 'sota_asr.dart';
import 'speaker_matcher.dart';
import 'sherpa_english_listener.dart';
import 'translator.dart';
import 'voice_detector.dart';

/// Loads the on-device engine: Sota ASR, NLLB translation and the WeSpeaker
/// voice embedder, from the files located by [OnDeviceModelStore.forApp].
///
/// Throws a [StateError] carrying [OnDeviceModelStore.describeMissing] when
/// model files are absent or empty.
///
/// [hurry] tells when the device is too hot for the slower translator, see
/// [TwoWayTranslator.hurry].
Future<OnDeviceEngine> loadOnDeviceEngine({bool Function()? hurry}) async {
  final store = await OnDeviceModelStore.forApp();
  final missing = store.describeMissing();
  if (missing.isNotEmpty) {
    throw StateError('$missing. ${store.describeLocation()}');
  }

  initBindings();

  // Not awaited: it only makes the first sentence faster.
  unawaited(warmUpWeights([store.kramaEncoder]));

  // Loads in its own isolate, so it can run alongside the models below.
  final english = _loadEnglish(store);

  final sotaTokens = await File(store.sotaTokens).readAsString();
  final sotaEncoder = await OnnxSotaEncoder.load(store.sotaEncoder);
  final translator = await _loadTranslator(store, hurry);
  final embedder =
      await SherpaVoiceEmbedder.load(modelPath: store.speakerModel);

  // A second copy of the voice model for the slow cores, where there are any.
  SherpaVoiceEmbedder? labelEmbedder;
  if (readSlowCoreMask() != 0) {
    try {
      labelEmbedder = await SherpaVoiceEmbedder.load(
          modelPath: store.speakerModel, slowCores: true);
    } catch (e) {
      debugPrint('Voice model for the slow cores failed to load: $e');
      labelEmbedder = null;
    }
  }

  // Optional voice activity detection: null when the Silero VAD file is not
  // installed or fails to load, so noise still reaches the models below.
  VoiceDetector? voice;
  if (store.hasVoiceDetector) {
    try {
      voice = SherpaVoiceDetector(modelPath: store.voiceDetectorModel);
    } catch (e) {
      debugPrint('Sherpa voice detector failed to load: $e');
      voice = null;
    }
  }

  // Optional second Khmer listener: null when the Krama files are not
  // installed or fail to load, so the first listener works alone.
  KramaAsr? secondEar;
  if (store.hasKrama) {
    try {
      final kramaTokens = await File(store.kramaTokens).readAsString();
      final kramaEncoder = await OnnxKramaModel.load(
        store.kramaEncoder,
        careful: store.hasKramaCareful
            ? (start: store.kramaCarefulStart, step: store.kramaCarefulStep)
            : null,
      );
      secondEar = KramaAsr(kramaTokens, kramaEncoder.call);
    } catch (e) {
      debugPrint('Krama second listener failed to load: $e');
      secondEar = null;
    }
  }

  // Optional overlap split: null when the overlap files are not installed
  // or fail to load, so one speaker's clip is still handled as before.
  OverlapSplitter? overlap;
  if (store.hasOverlap) {
    try {
      final who = await OnnxWhoTalks.load(store.overlapWho);
      final separator = await OnnxVoiceSeparator.load(store.overlapSeparate);
      overlap = OverlapSplitter(whoTalks: who.call, separate: separator.call);
    } catch (e) {
      debugPrint('Overlap splitter failed to load: $e');
      overlap = null;
    }
  }

  // Optional word check: null when the word list fails to load, so English
  // transcripts are translated without the made-up-word check.
  EnglishWords? englishWords;
  try {
    englishWords =
        EnglishWords(await rootBundle.loadString('assets/words/english_words.txt'));
  } catch (e) {
    debugPrint('English word list failed to load: $e');
    englishWords = null;
  }

  return OnDeviceEngine(
    asr: SotaAsr(sotaTokens, sotaEncoder.call),
    translator: translator,
    matcher: SpeakerMatcher(embedder),
    english: await english,
    voice: voice,
    secondEar: secondEar,
    overlap: overlap,
    labelEmbedder: labelEmbedder,
    englishWords: englishWords,
  );
}

/// The translator to use: NLLB, and Hy-MT for Khmer to English when its model file is
/// present and loads. English to Khmer stays with NLLB: there Hy-MT says something wrong
/// more often and needs several seconds a sentence. Without NLLB, Hy-MT does both; with
/// neither, the usual missing-files error is thrown.
Future<Translator> _loadTranslator(OnDeviceModelStore store, bool Function()? hurry) async {
  Translator? hyMt;
  if (store.hasHyMt) {
    try {
      final model = await NativeHyMtModel.load(
        store.hyMtModel,
        lowMemory: store.hyMtLowMemory,
      );
      hyMt = HyMtTranslator(model, shortInstruction: store.hyMtShortPrompt);
      debugPrint('Hy-MT: ${store.hyMtShortPrompt ? 'our own model' : 'full model'}'
          '${store.hyMtLowMemory ? ', low memory' : ''}');
    } catch (e) {
      debugPrint('Hy-MT failed to load: $e');
    }
  }
  if (hyMt == null) {
    final nllb = await _loadNllb(store);
    debugPrint('Translator: NLLB');
    return nllb;
  }
  try {
    final nllb = await _loadNllb(store);
    debugPrint('Translator: Hy-MT to English, NLLB to Khmer');
    return TwoWayTranslator(toEnglish: hyMt, toKhmer: nllb, hurry: hurry);
  } catch (e) {
    debugPrint('Translator: Hy-MT; NLLB failed to load: $e');
    return hyMt;
  }
}

Future<Translator> _loadNllb(OnDeviceModelStore store) async {
  final nllbMissing = <String>[
    if (!_presentAndNonEmpty(store.nllbEncoder)) 'nllb/encoder_model_quantized.onnx',
    if (!_presentAndNonEmpty(store.nllbDecoder)) 'nllb/decoder_kv.onnx',
    if (!_presentAndNonEmpty(store.nllbTokenizer)) 'nllb/tokenizer.json',
  ];
  if (nllbMissing.isNotEmpty) {
    throw StateError('${nllbMissing.join(', ')} are missing. ${store.describeLocation()}');
  }

  // 17 MB of JSON: parse off the UI thread so the screen doesn't freeze.
  final tokenizerPath = store.nllbTokenizer;
  final tokenizer = await Isolate.run(
      () => NllbTokenizer.fromJson(File(tokenizerPath).readAsStringSync()));
  final nllbModel = await OnnxNllbModel.load(
    encoderPath: store.nllbEncoder,
    decoderPath: store.nllbDecoder,
  );
  return NllbTranslator(tokenizer, nllbModel);
}

bool _presentAndNonEmpty(String path) {
  final file = File(path);
  return file.existsSync() && file.lengthSync() > 0;
}

/// Optional English speech support: null when the Whisper tiny or Parakeet
/// files are not installed or don't load, so the app still translates Khmer.
Future<EnglishListener?> _loadEnglish(OnDeviceModelStore store) async {
  if (!store.hasEnglish) return null;
  try {
    return await SherpaEnglishListener.load((
      langEncoder: store.whisperLangEncoder,
      langDecoder: store.whisperLangDecoder,
      model: store.parakeetModel,
      tokens: store.parakeetTokens,
    ));
  } catch (e) {
    debugPrint('Sherpa English listener failed to load: $e');
    return null;
  }
}

/// Reads the `weights.bin` next to each of [modelPaths] once, off the UI thread,
/// and returns how many bytes it read.
///
/// ONNX Runtime reads these weights in place, so without this the first sentence
/// waits while they come off the tablet's storage. Missing files are skipped.
Future<int> warmUpWeights(List<String> modelPaths) {
  final paths = [for (final path in modelPaths) '${File(path).parent.path}/weights.bin'];
  return Isolate.run(() {
    final buffer = Uint8List(1 << 20);
    var total = 0;
    for (final path in paths) {
      try {
        final file = File(path).openSync();
        try {
          for (var n = file.readIntoSync(buffer); n > 0; n = file.readIntoSync(buffer)) {
            total += n;
          }
        } finally {
          file.closeSync();
        }
      } on FileSystemException {
        continue;
      }
    }
    return total;
  });
}
