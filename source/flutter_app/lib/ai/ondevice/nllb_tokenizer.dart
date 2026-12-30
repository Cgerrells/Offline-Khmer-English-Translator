import 'dart:convert';

/// Pure-Dart NLLB SentencePiece/BPE tokenizer.
class NllbTokenizer {
  static const int eosId = 2;
  static const int unkId = 3;
  static const int khmerId = 256092;
  static const int englishId = 256047;

  static const int _sentinel = 0x2581; // U+2581
  static const String _sentinelChar = '\u2581';

  final Map<String, int> _vocab;
  final Map<String, int> _ranks;
  final Map<int, String> _pieces;
  final Map<String, List<String>> _cache = {};

  NllbTokenizer._(this._vocab, this._ranks)
      : _pieces = {for (final e in _vocab.entries) e.value: e.key};

  factory NllbTokenizer.fromJson(String tokenizerJson) {
    final data = jsonDecode(tokenizerJson) as Map<String, dynamic>;
    final model = data['model'] as Map<String, dynamic>;

    final vocabRaw = model['vocab'] as Map<String, dynamic>;
    final vocab = <String, int>{};
    vocabRaw.forEach((k, v) => vocab[k] = v as int);

    final mergesRaw = model['merges'] as List<dynamic>;
    final ranks = <String, int>{};
    for (var i = 0; i < mergesRaw.length; i++) {
      final m = mergesRaw[i];
      String key;
      if (m is String) {
        final sp = m.indexOf(' ');
        key = '${m.substring(0, sp)} ${m.substring(sp + 1)}';
      } else {
        final pair = m as List<dynamic>;
        key = '${pair[0]} ${pair[1]}';
      }
      ranks.putIfAbsent(key, () => i);
    }
    return NllbTokenizer._(vocab, ranks);
  }

  List<int> encode(String text, {int sourceLangId = khmerId}) {
    // 1. Normalize special whitespace to space; collapse runs of spaces.
    var s = text
        .replaceAll('\u200B', ' ')
        .replaceAll('\t', ' ')
        .replaceAll('\r', ' ')
        .replaceAll('\n', ' ');
    s = s.replaceAll(RegExp('  +'), ' ');

    // 2. Spaces -> sentinel; prepend sentinel if not already present.
    s = s.replaceAll(' ', _sentinelChar);
    if (s.isNotEmpty && !s.startsWith(_sentinelChar)) {
      s = _sentinelChar + s;
    }

    // 3. Split into words, each starting at a sentinel.
    final words = <String>[];
    final sb = StringBuffer();
    for (final r in s.runes) {
      if (r == _sentinel && sb.isNotEmpty) {
        words.add(sb.toString());
        sb.clear();
      }
      sb.write(String.fromCharCode(r));
    }
    if (sb.isNotEmpty) words.add(sb.toString());

    // 4-5. BPE per word; unknown symbols collapse into a single unkId.
    final ids = <int>[];
    var pendingUnk = false;
    for (final word in words) {
      for (final sym in _bpe(word)) {
        final id = _vocab[sym];
        if (id == null) {
          pendingUnk = true;
        } else {
          if (pendingUnk) {
            ids.add(unkId);
            pendingUnk = false;
          }
          ids.add(id);
        }
      }
    }
    if (pendingUnk) ids.add(unkId);

    // 6. Wrap with language id and eos.
    return [sourceLangId, ...ids, eosId];
  }

  List<String> _bpe(String word) {
    final cached = _cache[word];
    if (cached != null) return cached;

    final symbols = word.runes.map(String.fromCharCode).toList();
    while (symbols.length > 1) {
      var bestRank = 1 << 30;
      var bestIdx = -1;
      for (var i = 0; i < symbols.length - 1; i++) {
        final rank = _ranks['${symbols[i]} ${symbols[i + 1]}'];
        if (rank != null && rank < bestRank) {
          bestRank = rank;
          bestIdx = i;
        }
      }
      if (bestIdx < 0) break;
      symbols[bestIdx] = '${symbols[bestIdx]}${symbols[bestIdx + 1]}';
      symbols.removeAt(bestIdx + 1);
    }
    _cache[word] = symbols;
    return symbols;
  }

  String decode(List<int> ids) {
    final sb = StringBuffer();
    for (final id in ids) {
      if (id <= 3 || id >= 256001) continue;
      sb.write(_pieces[id] ?? '');
    }
    return sb.toString().replaceAll(_sentinelChar, ' ').trim();
  }
}
