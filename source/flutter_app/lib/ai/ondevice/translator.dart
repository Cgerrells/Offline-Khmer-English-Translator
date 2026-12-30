/// The translation contract every on-device translator implements.
abstract interface class Translator {
  /// Translates [khmer] to English. When [onPartial] is given it is called
  /// with the text decoded so far; when [isCancelled] returns true the
  /// translation stops and [TranslationCancelled] is thrown.
  Future<String> translate(
    String khmer, {
    void Function(String soFar)? onPartial,
    bool Function()? isCancelled,
  });

  /// Translates [english] to Khmer. When [onPartial] is given it is called
  /// with the translation so far; when [isCancelled] returns true the
  /// translation stops and [TranslationCancelled] is thrown.
  Future<String> translateToKhmer(
    String english, {
    void Function(String soFar)? onPartial,
    bool Function()? isCancelled,
  });
}

/// Uses the better translator for each direction.
class TwoWayTranslator implements Translator {
  const TwoWayTranslator({required this.toEnglish, required this.toKhmer, this.hurry});

  final Translator toEnglish;
  final Translator toKhmer;

  /// True while the device is too hot for [toEnglish]: [toKhmer], which is faster,
  /// then does both directions.
  final bool Function()? hurry;

  @override
  Future<String> translate(
    String khmer, {
    void Function(String soFar)? onPartial,
    bool Function()? isCancelled,
  }) =>
      (hurry?.call() ?? false ? toKhmer : toEnglish)
          .translate(khmer, onPartial: onPartial, isCancelled: isCancelled);

  @override
  Future<String> translateToKhmer(
    String english, {
    void Function(String soFar)? onPartial,
    bool Function()? isCancelled,
  }) =>
      toKhmer.translateToKhmer(english, onPartial: onPartial, isCancelled: isCancelled);
}

/// Thrown by [Translator.translate] when its `isCancelled` callback reports
/// cancellation between two pieces of the translation.
class TranslationCancelled implements Exception {
  const TranslationCancelled();

  @override
  String toString() => 'TranslationCancelled';
}

/// The gap after `.`, `!` or `?` (and a closing quote) before a capital,
/// digit or opening quote, but not after a title or an initial ("Dr. Lee").
final RegExp _sentenceEnd = RegExp(
    r'''(?<=[.!?]["'”’]?)(?<!\b(?:Mr|Mrs|Ms|Dr|St|[A-Z])\.)\s+(?=["'“‘]?[A-Z0-9])''');

/// Splits [text] into sentences at the gaps [splitSentences] describes.
List<String> splitSentences(String text) => text.trim().split(_sentenceEnd);