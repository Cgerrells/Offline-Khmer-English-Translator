import 'dart:typed_data';

/// How sure the on-device service is that an unknown voice matches a saved relative.
enum MatchConfidence { high, medium, low }

/// Outcome of matching one unknown voice against saved relatives.
class IdentifyResult {
  const IdentifyResult(this.matchLabel, this.confidence);

  /// The matching candidate's label ("P3"), or null for no match.
  final String? matchLabel;
  final MatchConfidence confidence;
}

/// One speaker turn returned by the on-device service for a clip.
class TranslatedSegment {
  TranslatedSegment({
    required this.speaker,
    this.start,
    this.end,
    required this.khmer,
    required this.english,
    this.cleanVoice = true,
    this.fromEnglish = false,
  });

  /// An existing reference label like "S2", or "NEW1", "NEW2"... for unknown voices.
  String speaker;

  /// Seconds into the chunk (approximate).
  double? start;
  double? end;

  /// Transcription in Khmer script ("" if none).
  String khmer;

  /// English translation ("" when the clip could not be understood or translated).
  String english;

  /// False when this stretch of audio may hold more than one voice (or no clear
  /// speech), so it must not be used as anyone's voice sample.
  bool cleanVoice;

  /// True when the piece was English speech: [english] is the transcription
  /// and [khmer] the translation into Khmer.
  final bool fromEnglish;

  @override
  bool operator ==(Object other) =>
      other is TranslatedSegment &&
      other.speaker == speaker &&
      other.start == start &&
      other.end == end &&
      other.khmer == khmer &&
      other.english == english &&
      other.fromEnglish == fromEnglish;

  @override
  int get hashCode => Object.hash(speaker, start, end, khmer, english, fromEnglish);

  @override
  String toString() =>
      'TranslatedSegment($speaker, $start-$end, khmer: "$khmer", english: "$english")';
}

/// A short clip containing only one known speaker's voice.
class SpeakerReference {
  const SpeakerReference({required this.label, required this.wav});

  /// "S1", "S2", ...
  final String label;

  /// WAV bytes, <= ~6 s.
  final Uint8List wav;
}