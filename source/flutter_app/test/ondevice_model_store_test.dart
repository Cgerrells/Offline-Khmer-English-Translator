import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/ondevice/model_store.dart';

void main() {
  late Directory temp;

  Future<File> makeFile(String rel, {int bytes = 10}) async {
    final file = File('${temp.path}${Platform.pathSeparator}$rel');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(List.filled(bytes, 7));
    return file;
  }

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('model_store_test');
  });

  tearDown(() async {
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  test('all files present: isReady and empty describeMissing', () async {
    await makeFile('sota/encoder.int8.onnx');
    await makeFile('sota/tokens.json');
    await makeFile('nllb/encoder_model_quantized.onnx');
    await makeFile('nllb/decoder_kv.onnx');
    await makeFile('nllb/tokenizer.json');
    await makeFile('speaker/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx');

    final store = OnDeviceModelStore(temp);
    expect(store.missingFiles(), isEmpty);
    expect(store.isReady, isTrue);
    expect(store.describeMissing(), '');
    expect(store.hasEnglish, isFalse);
    expect(File(store.sotaEncoder).existsSync(), isTrue);
    expect(File(store.sotaTokens).existsSync(), isTrue);
    expect(File(store.nllbEncoder).existsSync(), isTrue);
    expect(File(store.nllbDecoder).existsSync(), isTrue);
    expect(File(store.nllbTokenizer).existsSync(), isTrue);
    expect(File(store.speakerModel).existsSync(), isTrue);
    expect(File(store.sotaEncoder).isAbsolute, isTrue);
  });

  test('whisper and parakeet files present: hasEnglish true and isReady unaffected', () async {
    await makeFile('sota/encoder.int8.onnx');
    await makeFile('sota/tokens.json');
    await makeFile('nllb/encoder_model_quantized.onnx');
    await makeFile('nllb/decoder_kv.onnx');
    await makeFile('nllb/tokenizer.json');
    await makeFile('speaker/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx');
    await makeFile('whisper/lang-encoder.int8.onnx');
    await makeFile('whisper/lang-decoder.int8.onnx');
    await makeFile('parakeet/model.int8.onnx');
    await makeFile('parakeet/tokens.txt');

    final store = OnDeviceModelStore(temp);
    expect(store.hasEnglish, isTrue);
    expect(store.isReady, isTrue);
    expect(store.missingFiles(), isEmpty);
    expect(File(store.parakeetModel).existsSync(), isTrue);
    expect(File(store.parakeetTokens).existsSync(), isTrue);
  });

  test('one English file missing: hasEnglish false, isReady unaffected', () async {
    await makeFile('sota/encoder.int8.onnx');
    await makeFile('sota/tokens.json');
    await makeFile('nllb/encoder_model_quantized.onnx');
    await makeFile('nllb/decoder_kv.onnx');
    await makeFile('nllb/tokenizer.json');
    await makeFile('speaker/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx');
    await makeFile('whisper/lang-encoder.int8.onnx');
    await makeFile('whisper/lang-decoder.int8.onnx');
    await makeFile('parakeet/model.int8.onnx');
    // parakeet/tokens.txt absent.

    final store = OnDeviceModelStore(temp);
    expect(store.hasEnglish, isFalse);
    expect(store.isReady, isTrue);
    expect(store.missingFiles(), isEmpty);
  });

  test('empty English file counts as missing for hasEnglish', () async {
    await makeFile('sota/encoder.int8.onnx');
    await makeFile('sota/tokens.json');
    await makeFile('nllb/encoder_model_quantized.onnx');
    await makeFile('nllb/decoder_kv.onnx');
    await makeFile('nllb/tokenizer.json');
    await makeFile('speaker/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx');
    await makeFile('whisper/lang-encoder.int8.onnx');
    await makeFile('whisper/lang-decoder.int8.onnx');
    await makeFile('parakeet/model.int8.onnx');
    await makeFile('parakeet/tokens.txt', bytes: 0);

    final store = OnDeviceModelStore(temp);
    expect(store.hasEnglish, isFalse);
    expect(store.isReady, isTrue);
  });

  test('one missing file is reported by relative path', () async {
    await makeFile('sota/encoder.int8.onnx');
    await makeFile('sota/tokens.json');
    await makeFile('nllb/encoder_model_quantized.onnx');
    await makeFile('nllb/decoder_kv.onnx');
    await makeFile('nllb/tokenizer.json');
    // speaker model absent.

    final store = OnDeviceModelStore(temp);
    expect(store.missingFiles(), ['speaker/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx']);
    expect(store.isReady, isFalse);
  });

  test('empty (0 byte) file counts as missing', () async {
    await makeFile('sota/encoder.int8.onnx');
    await makeFile('sota/tokens.json', bytes: 0);
    await makeFile('nllb/encoder_model_quantized.onnx');
    await makeFile('nllb/decoder_kv.onnx');
    await makeFile('nllb/tokenizer.json');
    await makeFile('speaker/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx');

    final store = OnDeviceModelStore(temp);
    expect(store.missingFiles(), ['sota/tokens.json']);
    expect(store.isReady, isFalse);
  });

  test('describeMissing lists all missing relative paths', () async {
    await makeFile('sota/encoder.int8.onnx');
    // tokens, nllb models, tokenizer, speaker absent.

    final store = OnDeviceModelStore(temp);
    expect(
      store.describeMissing(),
      'Offline models are missing: sota/tokens.json, '
      'nllb/encoder_model_quantized.onnx, nllb/decoder_kv.onnx, '
      'nllb/tokenizer.json, speaker/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx',
    );
  });

  test('voice files present: hasKhmerVoice and hasEnglishVoice true, missingFiles unaffected', () async {
    await makeFile('sota/encoder.int8.onnx');
    await makeFile('sota/tokens.json');
    await makeFile('nllb/encoder_model_quantized.onnx');
    await makeFile('nllb/decoder_kv.onnx');
    await makeFile('nllb/tokenizer.json');
    await makeFile('speaker/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx');
    await makeFile('tts/km/plan.onnx');
    await makeFile('tts/km/sound-fixed.onnx');
    await makeFile('tts/km/tokens.txt');
    await makeFile('tts/en/model.onnx');
    await makeFile('tts/en/tokens.txt');
    await makeFile('tts/en/espeak-ng-data/phontab');

    final store = OnDeviceModelStore(temp);
    expect(store.hasKhmerVoice, isTrue);
    expect(store.hasEnglishVoice, isTrue);
    expect(store.missingFiles(), isEmpty);
    expect(File(store.khmerVoicePlan).existsSync(), isTrue);
    expect(File(store.khmerVoiceSound).existsSync(), isTrue);
    expect(File(store.khmerVoiceTokens).existsSync(), isTrue);
    expect(File(store.englishVoiceModel).existsSync(), isTrue);
    expect(File(store.englishVoiceTokens).existsSync(), isTrue);
    expect(Directory(store.englishVoiceData).existsSync(), isTrue);
  });

  test('no voice files: hasKhmerVoice and hasEnglishVoice false', () async {
    final store = OnDeviceModelStore(temp);
    expect(store.hasKhmerVoice, isFalse);
    expect(store.hasEnglishVoice, isFalse);
  });

  test('vad file present: hasVoiceDetector true and missingFiles unaffected', () async {
    await makeFile('sota/encoder.int8.onnx');
    await makeFile('sota/tokens.json');
    await makeFile('nllb/encoder_model_quantized.onnx');
    await makeFile('nllb/decoder_kv.onnx');
    await makeFile('nllb/tokenizer.json');
    await makeFile('speaker/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx');
    await makeFile('vad/silero_vad.onnx');

    final store = OnDeviceModelStore(temp);
    expect(store.hasVoiceDetector, isTrue);
    expect(store.missingFiles(), isEmpty);
    expect(store.isReady, isTrue);
    expect(File(store.voiceDetectorModel).existsSync(), isTrue);
    expect(File(store.voiceDetectorModel).isAbsolute, isTrue);
  });

  test('vad file absent or empty: hasVoiceDetector false', () async {
    final store = OnDeviceModelStore(temp);
    expect(store.hasVoiceDetector, isFalse);

    await makeFile('vad/silero_vad.onnx', bytes: 0);
    expect(store.hasVoiceDetector, isFalse);

    await makeFile('vad/silero_vad.onnx');
    expect(store.hasVoiceDetector, isTrue);
  });

  test('overlap files present: hasOverlap true and missingFiles unaffected', () async {
    await makeFile('sota/encoder.int8.onnx');
    await makeFile('sota/tokens.json');
    await makeFile('nllb/encoder_model_quantized.onnx');
    await makeFile('nllb/decoder_kv.onnx');
    await makeFile('nllb/tokenizer.json');
    await makeFile('speaker/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx');
    await makeFile('overlap/who.onnx');
    await makeFile('overlap/separate.onnx');

    final store = OnDeviceModelStore(temp);
    expect(store.hasOverlap, isTrue);
    expect(store.missingFiles(), isEmpty);
    expect(store.isReady, isTrue);
    expect(File(store.overlapWho).existsSync(), isTrue);
    expect(File(store.overlapSeparate).existsSync(), isTrue);
    expect(File(store.overlapWho).isAbsolute, isTrue);
  });

  test('one overlap file absent or empty: hasOverlap false, not in missingFiles', () async {
    await makeFile('sota/encoder.int8.onnx');
    await makeFile('sota/tokens.json');
    await makeFile('nllb/encoder_model_quantized.onnx');
    await makeFile('nllb/decoder_kv.onnx');
    await makeFile('nllb/tokenizer.json');
    await makeFile('speaker/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx');

    final store = OnDeviceModelStore(temp);
    expect(store.hasOverlap, isFalse);

    await makeFile('overlap/who.onnx');
    expect(store.hasOverlap, isFalse);

    await makeFile('overlap/separate.onnx');
    expect(store.hasOverlap, isTrue);

    await makeFile('overlap/separate.onnx', bytes: 0);
    expect(store.hasOverlap, isFalse);
    expect(store.missingFiles(), isEmpty);
  });

  test('empty Khmer voice file counts as missing for hasKhmerVoice', () async {
    await makeFile('tts/km/plan.onnx');
    await makeFile('tts/km/sound-fixed.onnx');
    await makeFile('tts/km/tokens.txt', bytes: 0);

    final store = OnDeviceModelStore(temp);
    expect(store.hasKhmerVoice, isFalse);
  });

  test('hymt model present and no nllb files: nothing is missing', () async {
    await makeFile('sota/encoder.int8.onnx');
    await makeFile('sota/tokens.json');
    await makeFile('speaker/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx');
    await makeFile('hymt/model.gguf');

    final store = OnDeviceModelStore(temp);
    expect(store.hasHyMt, isTrue);
    expect(store.hyMtLowMemory, isFalse);
    expect(store.missingFiles(), isEmpty);
    expect(store.isReady, isTrue);
    expect(File(store.hyMtModel).existsSync(), isTrue);
  });

  test('hymt low-memory marker: hyMtLowMemory true', () async {
    await makeFile('hymt/model.gguf');
    await makeFile('hymt/low-memory');

    final store = OnDeviceModelStore(temp);
    expect(store.hyMtLowMemory, isTrue);
  });

  test('hymt short-prompt marker: hyMtShortPrompt true only with it', () async {
    await makeFile('hymt/model.gguf');
    final store = OnDeviceModelStore(temp);
    expect(store.hyMtShortPrompt, isFalse);
    await makeFile('hymt/short-prompt');
    expect(store.hyMtShortPrompt, isTrue);
  });

  test('no hymt and no nllb files: the nllb files are missing', () async {
    await makeFile('sota/encoder.int8.onnx');
    await makeFile('sota/tokens.json');
    await makeFile('speaker/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx');

    final store = OnDeviceModelStore(temp);
    expect(store.hasHyMt, isFalse);
    expect(store.missingFiles(),
        containsAll(['nllb/encoder_model_quantized.onnx', 'nllb/decoder_kv.onnx', 'nllb/tokenizer.json']));
  });

  test('English voice without a non-empty phontab has no English voice', () async {
    await makeFile('tts/en/model.onnx');
    await makeFile('tts/en/tokens.txt');
    // phontab absent.

    final store = OnDeviceModelStore(temp);
    expect(store.hasEnglishVoice, isFalse);

    await makeFile('tts/en/espeak-ng-data/phontab', bytes: 0);
    expect(store.hasEnglishVoice, isFalse);

    await makeFile('tts/en/espeak-ng-data/phontab');
    expect(store.hasEnglishVoice, isTrue);
  });
}
