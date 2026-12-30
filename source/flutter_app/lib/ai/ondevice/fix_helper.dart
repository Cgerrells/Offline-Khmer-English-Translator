import 'dart:typed_data';

/// What one clip said, for the Fix screen: no line and no speaker comes from it.
class HeardOnce {
  const HeardOnce({
    required this.said,
    required this.meaning,
    required this.fromEnglish,
  });

  /// What was heard: the Khmer text, or the English words when the clip was
  /// English.
  final String said;

  /// The translation of [said]: English for Khmer speech, Khmer for English.
  final String meaning;

  /// True when [said] is English and [meaning] is its Khmer translation.
  final bool fromEnglish;
}

/// The remembered translation of a sentence, or null.
typedef FixLookup = String? Function(String said, {required bool fromEnglish});

/// Listens to and translates one clip for the Fix screen, without making a
/// line or a speaker.
abstract class FixHelper {
  /// Null when nothing clear was heard.
  Future<HeardOnce?> listenOnce(Uint8List wav);

  /// Translates [text] alone: the remembered fix when there is one, else the
  /// translator.
  Future<String> translateText(String text, {required bool fromEnglish});
}
