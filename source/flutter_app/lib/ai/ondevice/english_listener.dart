import 'dart:typed_data';

/// Detects English speech and transcribes it, so an English piece of a clip
/// can be translated to Khmer instead of run through the Khmer ASR.
abstract class EnglishListener {
  /// True when [samples] (mono float PCM at 16 kHz) is English speech.
  Future<bool> isEnglish(Float32List samples);

  /// The English transcription of [samples].
  Future<String> transcribe(Float32List samples);
}