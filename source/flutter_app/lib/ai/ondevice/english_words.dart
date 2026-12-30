/// Checks English text against a list of real words, to spot made-up words
/// the listener invented when it could not understand.
///
/// A word with a capital counts as real because the listener writes names
/// that way.
class EnglishWords {
  EnglishWords(String wordList)
      : _words = wordList
            .split('\n')
            .map((line) => line.trim())
            .where((line) => line.isNotEmpty)
            .toSet();

  final Set<String> _words;

  // Contractions and possessives stripped from a word before the check.
  static const _suffixes = [
    "'s",
    "n't",
    "'re",
    "'ve",
    "'ll",
    "'d",
    "'m",
    "s'",
    "'",
  ];

  // Stems that are real on their own even when not in the list.
  static const _stems = {
    'ca', 'wo', 'sha', 'ai', 'don', 'isn', 'doesn', 'didn', 'wasn', 'couldn',
    'wouldn', 'shouldn', 'hasn', 'haven', 'hadn', 'aren', 'weren',
  };

  // Common endings tried against the list: (ending, replacement).
  static const _strips = [
    ('s', ''),
    ('es', ''),
    ('ed', ''),
    ('ed', 'e'),
    ('ing', ''),
    ('ing', 'e'),
    ('ly', ''),
    ('er', ''),
    ('ise', 'ize'),
    ('ised', 'ized'),
    ('ising', 'izing'),
    ('our', 'or'),
  ];

  static final _wordPattern = RegExp(r"[A-Za-z][A-Za-z'\u2019-]*");
  static final _digitPattern = RegExp(r'[0-9]');

  /// Whether [w] is a real word: capitals and digits count as real, and so do
  /// contractions, hyphen parts found in the list, and common inflections.
  bool _real(String w) {
    w = w.replaceAll('\u2019', "'");
    if ((w[0] == w[0].toUpperCase() && w[0] != w[0].toLowerCase()) ||
        _digitPattern.hasMatch(w)) {
      return true;
    }
    w = w.toLowerCase();
    for (var part in w.split('-')) {
      for (final s in _suffixes) {
        if (part.endsWith(s) && part.length > s.length) {
          part = part.substring(0, part.length - s.length);
          break;
        }
      }
      if (_words.contains(part) || part.isEmpty) continue;
      if (_stems.contains(part)) continue;
      if (_strips.any((sr) =>
          part.endsWith(sr.$1) &&
          _words.contains(part.substring(0, part.length - sr.$1.length) + sr.$2))) {
        continue;
      }
      return false;
    }
    return true;
  }

  /// Number of words in [text], by the same rule as the reference: runs of
  /// letters, apostrophes and hyphens starting with a letter.
  int countWords(String text) => _wordPattern.allMatches(text).length;

  /// Number of words in [text] that are not in the list.
  int countMadeUp(String text) =>
      _wordPattern.allMatches(text).where((m) => !_real(m[0]!)).length;

  /// True when [text] has at least one made-up word and made-up words are at
  /// least a tenth of all its words: the listener was guessing.
  bool hasTooManyMadeUp(String text) {
    final madeUp = countMadeUp(text);
    final words = countWords(text);
    return madeUp >= 1 && madeUp * 10 >= words;
  }
}