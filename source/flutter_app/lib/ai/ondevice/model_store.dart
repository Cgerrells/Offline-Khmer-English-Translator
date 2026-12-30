import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Locates the offline model files pushed to device storage.
///
/// Expected layout under [root]:
///   sota/encoder.int8.onnx
///   sota/tokens.json
///   nllb/encoder_model_quantized.onnx
///   nllb/decoder_kv.onnx
///   nllb/tokenizer.json
///   speaker/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx
///
/// Optional (not part of [missingFiles]):
///   hymt/model.gguf (Hy-MT: translates instead of NLLB when present; the
///                    three nllb files are then not required either)
///   hymt/low-memory (empty marker: Hy-MT runs without the private weight copy)
///   hymt/short-prompt (empty marker: the model is our own trimmed one, which
///                      was trained with a short instruction)
///   vad/silero_vad.onnx (Silero VAD: tells voice from household noise)
///   whisper/lang-encoder.int8.onnx (tiny: tells English from Khmer)
///   whisper/lang-decoder.int8.onnx
///   parakeet/model.int8.onnx (Parakeet: writes English down)
///   parakeet/tokens.txt
///   krama/encoder.int8.onnx (Krama: second Khmer listener)
///   krama/tokens.json
///   overlap/who.onnx (pyannote segmentation: works out who talks when)
///   overlap/separate.onnx (separates two voices in one clip)
///   tts/km/plan.onnx (VITS: speaks Khmer; made by tools/make_khmer_voice.py)
///   tts/km/sound-fixed.onnx
///   tts/km/tokens.txt
///   tts/en/model.onnx (VITS: speaks English)
///   tts/en/tokens.txt
///   tts/en/espeak-ng-data/phontab (English voice needs the espeak-ng data)
class OnDeviceModelStore {
  OnDeviceModelStore(this.root);

  /// Root directory that contains the model folders.
  final Directory root;

  static const String _sotaEncoderRel = 'sota/encoder.int8.onnx';
  static const String _sotaTokensRel = 'sota/tokens.json';
  static const String _nllbEncoderRel = 'nllb/encoder_model_quantized.onnx';
  static const String _nllbDecoderRel = 'nllb/decoder_kv.onnx';
  static const String _nllbTokenizerRel = 'nllb/tokenizer.json';
  static const String _speakerRel =
      'speaker/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx';
  static const String _whisperLangEncoderRel = 'whisper/lang-encoder.int8.onnx';
  static const String _whisperLangDecoderRel = 'whisper/lang-decoder.int8.onnx';
  static const String _vadSileroRel = 'vad/silero_vad.onnx';
  static const String _parakeetModelRel = 'parakeet/model.int8.onnx';
  static const String _parakeetTokensRel = 'parakeet/tokens.txt';
  static const String _kramaEncoderRel = 'krama/encoder.int8.onnx';
  static const String _kramaTokensRel = 'krama/tokens.json';
  static const String _kramaCarefulStartRel = 'krama/careful-start.onnx';
  static const String _kramaCarefulStepRel = 'krama/careful-step.onnx';
  static const String _overlapWhoRel = 'overlap/who.onnx';
  static const String _overlapSeparateRel = 'overlap/separate.onnx';
  static const String _ttsKmPlanRel = 'tts/km/plan.onnx';
  static const String _ttsKmSoundRel = 'tts/km/sound-fixed.onnx';
  static const String _ttsKmTokensRel = 'tts/km/tokens.txt';
  static const String _ttsEnModelRel = 'tts/en/model.onnx';
  static const String _ttsEnTokensRel = 'tts/en/tokens.txt';
  static const String _ttsEnDataRel = 'tts/en/espeak-ng-data';
  static const String _hymtModelRel = 'hymt/model.gguf';
  static const String _hymtLowMemoryRel = 'hymt/low-memory';
  static const String _hymtShortPromptRel = 'hymt/short-prompt';

  static const List<String> _allRel = [
    _sotaEncoderRel,
    _sotaTokensRel,
    _nllbEncoderRel,
    _nllbDecoderRel,
    _nllbTokenizerRel,
    _speakerRel,
  ];

  /// Absolute path to the Sota ASR encoder model.
  String get sotaEncoder => '${root.path}${Platform.pathSeparator}$_sotaEncoderRel';

  /// Absolute path to the Sota ASR vocabulary (tokens.json).
  String get sotaTokens => '${root.path}${Platform.pathSeparator}$_sotaTokensRel';

  /// Absolute path to the NLLB encoder model.
  String get nllbEncoder => '${root.path}${Platform.pathSeparator}$_nllbEncoderRel';

  /// Absolute path to the NLLB argmax decoder model.
  String get nllbDecoder => '${root.path}${Platform.pathSeparator}$_nllbDecoderRel';

  /// Absolute path to the NLLB tokenizer file.
  String get nllbTokenizer => '${root.path}${Platform.pathSeparator}$_nllbTokenizerRel';

  /// Absolute path to the Hy-MT translation model.
  String get hyMtModel => '${root.path}${Platform.pathSeparator}$_hymtModelRel';

  /// True when the Hy-MT model file is present and non-empty. Not part of
  /// [missingFiles]: the app translates with NLLB when it is absent, and the
  /// three nllb files are not required when it is present.
  bool get hasHyMt => _presentAndNonEmpty(_hymtModelRel);

  /// True when the `hymt/low-memory` marker file exists: Hy-MT then runs
  /// without the private copy of the weights.
  bool get hyMtLowMemory =>
      File('${root.path}${Platform.pathSeparator}$_hymtLowMemoryRel').existsSync();

  /// True when the `hymt/short-prompt` marker file exists: the model is our
  /// own trimmed Hy-MT, see [HyMtTranslator.shortInstruction].
  bool get hyMtShortPrompt =>
      File('${root.path}${Platform.pathSeparator}$_hymtShortPromptRel').existsSync();

  /// Absolute path to the 3D-Speaker CAM++ speaker verification model.
  String get speakerModel => '${root.path}${Platform.pathSeparator}$_speakerRel';

  /// Absolute paths to the small Whisper model that identifies the language.
  String get whisperLangEncoder => '${root.path}${Platform.pathSeparator}$_whisperLangEncoderRel';
  String get whisperLangDecoder => '${root.path}${Platform.pathSeparator}$_whisperLangDecoderRel';

  /// Absolute path to the Silero VAD model that tells voice from noise.
  String get voiceDetectorModel => '${root.path}${Platform.pathSeparator}$_vadSileroRel';

  /// True when the Silero VAD model is present and non-empty. Not part of
  /// [missingFiles]: the app works without it.
  bool get hasVoiceDetector => _presentAndNonEmpty(_vadSileroRel);

  /// Absolute path to the Parakeet model used for English transcription.
  String get parakeetModel => '${root.path}${Platform.pathSeparator}$_parakeetModelRel';

  /// Absolute path to the Parakeet vocabulary.
  String get parakeetTokens => '${root.path}${Platform.pathSeparator}$_parakeetTokensRel';

  /// Absolute path to the half of the Khmer voice that plans a sentence.
  String get khmerVoicePlan => '${root.path}${Platform.pathSeparator}$_ttsKmPlanRel';

  /// Absolute path to the half of the Khmer voice that turns the plan into sound.
  String get khmerVoiceSound => '${root.path}${Platform.pathSeparator}$_ttsKmSoundRel';

  /// Absolute path to the Khmer voice vocabulary.
  String get khmerVoiceTokens => '${root.path}${Platform.pathSeparator}$_ttsKmTokensRel';

  /// Absolute path to the English VITS voice model.
  String get englishVoiceModel => '${root.path}${Platform.pathSeparator}$_ttsEnModelRel';

  /// Absolute path to the English voice vocabulary.
  String get englishVoiceTokens => '${root.path}${Platform.pathSeparator}$_ttsEnTokensRel';

  /// Absolute path to the espeak-ng data folder the English voice needs.
  String get englishVoiceData => '${root.path}${Platform.pathSeparator}$_ttsEnDataRel';

  /// True when the Khmer voice model and tokens are present and non-empty.
  /// Not part of [missingFiles]: the app works without the voices.
  bool get hasKhmerVoice =>
      _presentAndNonEmpty(_ttsKmPlanRel) &&
      _presentAndNonEmpty(_ttsKmSoundRel) &&
      _presentAndNonEmpty(_ttsKmTokensRel);

  /// True when the English voice model, tokens and the espeak-ng data folder
  /// (with a non-empty phontab file) are present. Not part of [missingFiles].
  bool get hasEnglishVoice =>
      _presentAndNonEmpty(_ttsEnModelRel) &&
      _presentAndNonEmpty(_ttsEnTokensRel) &&
      _presentAndNonEmpty('$_ttsEnDataRel${Platform.pathSeparator}phontab');

  /// True when all optional English files are present and non-empty: the
  /// Whisper tiny language models and the Parakeet transcription model.
  /// They are not part of [missingFiles]: the app works without them.
  bool get hasEnglish =>
      _presentAndNonEmpty(_whisperLangEncoderRel) &&
      _presentAndNonEmpty(_whisperLangDecoderRel) &&
      _presentAndNonEmpty(_parakeetModelRel) &&
      _presentAndNonEmpty(_parakeetTokensRel);

  /// Absolute path to the Krama encoder model, the second Khmer listener.
  String get kramaEncoder => '${root.path}${Platform.pathSeparator}$_kramaEncoderRel';

  /// Absolute path to the Krama vocabulary (tokens.json).
  String get kramaTokens => '${root.path}${Platform.pathSeparator}$_kramaTokensRel';

  /// True when the Krama encoder and tokens are present and non-empty. Not
  /// part of [missingFiles]: the app works without the second listener.
  bool get hasKrama =>
      _presentAndNonEmpty(_kramaEncoderRel) &&
      _presentAndNonEmpty(_kramaTokensRel);

  /// True when the Krama listener's careful search is installed. The listener
  /// works without it.
  bool get hasKramaCareful =>
      _presentAndNonEmpty(_kramaCarefulStartRel) &&
      _presentAndNonEmpty(_kramaCarefulStepRel);

  /// Absolute path to the model that prepares a clip for the careful search.
  String get kramaCarefulStart =>
      '${root.path}${Platform.pathSeparator}$_kramaCarefulStartRel';

  /// Absolute path to the model that suggests the next word of the careful search.
  String get kramaCarefulStep =>
      '${root.path}${Platform.pathSeparator}$_kramaCarefulStepRel';

  /// Absolute path to the pyannote segmentation model, which works out who
  /// talks when in a clip.
  String get overlapWho => '${root.path}${Platform.pathSeparator}$_overlapWhoRel';

  /// Absolute path to the voice separation model, which separates two
  /// voices mixed in one clip.
  String get overlapSeparate =>
      '${root.path}${Platform.pathSeparator}$_overlapSeparateRel';

  /// True when both overlap models are present and non-empty. Not part of
  /// [missingFiles]: the app works without them, and one speaker's clip is
  /// handled as before.
  bool get hasOverlap =>
      _presentAndNonEmpty(_overlapWhoRel) &&
      _presentAndNonEmpty(_overlapSeparateRel);

  bool _presentAndNonEmpty(String rel) {
    final file = File('${root.path}${Platform.pathSeparator}$rel');
    if (!file.existsSync()) return false;
    return file.lengthSync() > 0;
  }

  /// Relative paths of expected files that are absent or empty (0 bytes).
  /// The three nllb files are left out when the Hy-MT model is present.
  List<String> missingFiles() {
    final missing = <String>[];
    for (final rel in _allRel) {
      if (hasHyMt && rel.startsWith('nllb/')) continue;
      final file = File('${root.path}${Platform.pathSeparator}$rel');
      if (!file.existsSync()) {
        missing.add(rel);
        continue;
      }
      final length = file.lengthSync();
      if (length == 0) {
        missing.add(rel);
      }
    }
    return missing;
  }

  /// True when every expected model file is present and non-empty.
  bool get isReady => missingFiles().isEmpty;

  /// Short plain-English sentence for the UI, or "" when ready.
  String describeMissing() {
    final missing = missingFiles();
    if (missing.isEmpty) return '';
    return 'Offline models are missing: ${missing.join(', ')}';
  }

  /// Where the store looked and what the system said, for the "models missing"
  /// message, so a wrong folder or a blocked read can be told apart.
  String describeLocation() {
    String listing;
    try {
      listing = root.existsSync()
          ? 'folder lists ${root.listSync().length} items'
          : 'folder does not exist';
    } catch (e) {
      listing = 'cannot list folder: $e';
    }
    String firstRead;
    try {
      final f = File(sotaTokens);
      final raf = f.openSync();
      raf.readByteSync();
      raf.closeSync();
      firstRead = 'tokens file reads OK';
    } catch (e) {
      firstRead = 'tokens file read failed: $e';
    }
    return 'Looked in ${root.path} ($listing; $firstRead).';
  }

  /// Store rooted at `external storage/models` (or app support dir fallback).
  static Future<OnDeviceModelStore> forApp() async {
    Directory? base;
    try {
      base = await getExternalStorageDirectory();
    } catch (_) {
      base = null;
    }
    base ??= await getApplicationSupportDirectory();
    return OnDeviceModelStore(Directory('${base.path}/models'));
  }
}