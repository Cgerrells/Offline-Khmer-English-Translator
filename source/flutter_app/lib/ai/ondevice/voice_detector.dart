import 'dart:typed_data';

/// Tells whether mono 16 kHz float samples in -1..1 hold a human voice.
///
/// Used to keep household noise from becoming a line or a new speaker.
abstract class VoiceDetector {
  /// True when [samples] hold at least a short stretch of voice.
  bool hasVoice(Float32List samples);
}