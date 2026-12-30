/// The language someone is speaking.
enum SpokenLanguage { khmer, english }

/// A translator that can be told which language the next clips are in.
abstract interface class LanguageLock {
  /// The language of the clips handed over from now on; null lets the models tell.
  /// Clips already handed over keep theirs.
  set onlyLanguage(SpokenLanguage? value);
}
