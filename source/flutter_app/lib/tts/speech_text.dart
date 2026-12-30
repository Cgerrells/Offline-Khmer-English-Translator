/// A stretch of text one voice can read.
typedef SpeechPart = ({String text, bool khmer});

/// Splits [text] into parts for the Khmer and the English voice. The Khmer voice
/// only knows Khmer letters, so numbers become Khmer words and Latin names
/// ("Miller") go to the English voice. There is one part per sentence, so the first can
/// be heard while the next is prepared.
List<SpeechPart> speechParts(String text, {required bool khmer}) {
  final clean = text.replaceAll('\u200B', '').trim();
  if (clean.isEmpty) return const [];
  if (!khmer) {
    return [
      for (final s in clean.split(RegExp(r'(?<=[.!?])\s+')))
        if (s.contains(RegExp(r'[A-Za-z0-9]'))) (text: s.trim(), khmer: false),
    ];
  }
  final parts = <SpeechPart>[];
  final spoken = clean.replaceAllMapped(
    RegExp(r'[0-9០-៩]+(?:,[0-9]{3})*(?:\.[0-9០-៩]+)?%?'),
    (m) => ' ${_khmerNumber(m[0]!)} ',
  );
  for (final sentence in spoken.split(RegExp(r'[។៕?!\n]+'))) {
    for (final m in RegExp(r"[A-Za-zÀ-ÿ][A-Za-zÀ-ÿ'’.\- ]*|[^A-Za-zÀ-ÿ]+").allMatches(sentence)) {
      final piece = m[0]!.trim();
      final latin = piece.contains(RegExp(r'[A-Za-zÀ-ÿ]'));
      if (latin || piece.contains(RegExp(r'[\u1780-\u17B3]'))) {
        parts.add((text: piece.replaceAll(RegExp(r'\s+'), ' '), khmer: !latin));
      }
    }
  }
  return parts;
}

const _ones = ['', 'មួយ', 'ពីរ', 'បី', 'បួន', 'ប្រាំ', 'ប្រាំមួយ', 'ប្រាំពីរ', 'ប្រាំបី', 'ប្រាំបួន'];
const _tens = ['', 'ដប់', 'ម្ភៃ', 'សាមសិប', 'សែសិប', 'ហាសិប', 'ហុកសិប', 'ចិតសិប', 'ប៉ែតសិប', 'កៅសិប'];
const _zero = 'សូន្យ';

String _khmerNumber(String written) {
  final percent = written.endsWith('%');
  final digits = written.replaceAll(RegExp('[,%]'), '').replaceAllMapped(
      RegExp('[០-៩]'), (m) => '${m[0]!.codeUnitAt(0) - 0x17E0}');
  final parts = digits.split('.');
  String digitByDigit(String s) =>
      s.split('').map((d) => d == '0' ? _zero : _ones[int.parse(d)]).join(' ');
  // Phone numbers and the like are read digit by digit.
  final asDigits = parts[0].length > 9 || (parts[0].length > 1 && parts[0].startsWith('0'));
  var words = asDigits ? digitByDigit(parts[0]) : khmerNumberWords(int.parse(parts[0]));
  if (parts.length > 1) words += ' ចុច ${digitByDigit(parts[1])}';
  return percent ? '$words ភាគរយ' : words;
}

/// [n] (0 to 999,999,999) in Khmer words, e.g. 125 = one hundred, twenty, five.
String khmerNumberWords(int n) {
  if (n == 0) return _zero;
  final out = StringBuffer();
  if (n >= 1000000) {
    out.write('${khmerNumberWords(n ~/ 1000000)}លាន');
    n %= 1000000;
  }
  for (final (size, name) in const [(100000, 'សែន'), (10000, 'ម៉ឺន'), (1000, 'ពាន់'), (100, 'រយ')]) {
    if (n >= size) out.write('${_ones[n ~/ size]}$name');
    n %= size;
  }
  out
    ..write(_tens[n ~/ 10])
    ..write(_ones[n % 10]);
  return out.toString();
}
