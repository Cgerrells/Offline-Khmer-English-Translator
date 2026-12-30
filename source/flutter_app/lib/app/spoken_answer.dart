import '../storage/family_store.dart';

/// What the user said in answer to one of the app's questions.
sealed class SpokenAnswer {}

class SaidYes extends SpokenAnswer {}

class SaidNo extends SpokenAnswer {}

class SaidName extends SpokenAnswer {
  SaidName(this.name);
  final String name;
}

/// Lower-cased words with punctuation removed (apostrophes kept, curly ones straightened).
List<String> _words(String text) => text
    .toLowerCase()
    .replaceAll(RegExp('[\u2018\u2019\u02BC`]'), "'")
    .replaceAll(RegExp(r"[^\p{L}\p{N}'\s]", unicode: true), ' ')
    .split(RegExp(r'\s+'))
    .where((w) => w.isNotEmpty && w != "'")
    .toList();

const _noWords = {'no', 'nope', 'nah', 'not', 'wrong', "isn't", 'isnt'};
const _yesWords = {'yes', 'yeah', 'yep', 'yup', 'correct', 'right'};

/// "Yes" / "no" from the English text of an answer; null = not understood.
/// "No" wins when both appear ("that's not right").
SpokenAnswer? parseYesNo(String english) {
  final words = _words(english);
  if (words.isEmpty) return null;
  final joined = ' ${words.join(' ')} ';
  if (words.any(_noWords.contains) || joined.contains(" it's not ")) return SaidNo();
  if (words.any(_yesWords.contains) || joined.contains(' it is ')) return SaidYes();
  return null;
}

/// Leading phrases stripped from a spoken name, longest first.
const _namePrefixes = [
  ['that', 'is', 'my'],
  ["that's", 'my'],
  ["it's", 'my'],
  ['it', 'is', 'my'],
  ['this', 'is', 'my'],
  ['it', 'is'],
  ['this', 'is'],
  ['that', 'is'],
  ["it's"],
  ["that's"],
  ['my'],
  // Leading "yes" and filler ("Yes, it's Grandma", "Um, so this is Dara").
  ['yes'],
  ['yeah'],
  ['oh'],
  ['um'],
  ['umm'],
  ['uh'],
  ['so'],
];

/// Phrases that mean "I can't / won't say", anywhere in the answer.
const _notANamePhrases = [
  "don't know",
  'dont know',
  'do not know',
  'dunno',
  'no idea',
  'not sure',
  'never mind',
  'nevermind',
];

/// What is left after the prefixes that still isn't a relative's name.
const _notANames = {'skip', 'me', 'myself'};

/// Longest name accepted; anything longer is a sentence, not a name.
const _maxNameWords = 4;

/// The name in an answer like "That's Uncle Dara": leading yes / filler and prefix stripped,
/// title-cased. Null when nothing is left, or when it isn't a name: "I don't know",
/// "skip", "it's me", or more than four words (chatter).
String? parseName(String english) {
  var words = _words(english);
  final joined = ' ${words.join(' ')} ';
  if (_notANamePhrases.any((p) => joined.contains(' $p '))) return null;
  var stripped = true;
  while (stripped && words.isNotEmpty) {
    stripped = false;
    for (final prefix in _namePrefixes) {
      if (words.length >= prefix.length && _startsWith(words, prefix)) {
        words = words.sublist(prefix.length);
        stripped = true;
        break;
      }
    }
  }
  if (words.isEmpty || words.length > _maxNameWords) return null;
  if (words.length == 1 && _notANames.contains(words.single)) return null;
  return words.map((w) => w[0].toUpperCase() + w.substring(1)).join(' ');
}

bool _startsWith(List<String> words, List<String> prefix) {
  for (var i = 0; i < prefix.length; i++) {
    if (words[i] != prefix[i]) return false;
  }
  return true;
}

const _relations = {'aunt', 'uncle', 'grandma', 'grandpa', 'cousin'};

/// The name without a leading relation word ("Aunt Sophea" → "sophea"); lower-cased.
String _bare(List<String> words) =>
    (words.length > 1 && _relations.contains(words.first) ? words.sublist(1) : words).join(' ');

/// The saved person [name] refers to: an exact match (any case) first, otherwise a match
/// ignoring a leading aunt/uncle/grandma/grandpa/cousin on either side.
SavedPerson? matchPerson(String name, List<SavedPerson> people) {
  final words = _words(name);
  if (words.isEmpty) return null;
  final exact = words.join(' ');
  for (final p in people) {
    if (_words(p.name).join(' ') == exact) return p;
  }
  final bare = _bare(words);
  if (_relations.contains(bare)) return null;
  for (final p in people) {
    if (_bare(_words(p.name)) == bare) return p;
  }
  return null;
}
