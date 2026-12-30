import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/ondevice/english_words.dart';

void main() {
  test('every case in english_words_cases.json', () {
    final cases = jsonDecode(
        File('test/data/english_words_cases.json').readAsStringSync()) as List;
    final words = EnglishWords(File('assets/words/english_words.txt').readAsStringSync());
    for (final c in cases) {
      final text = c['text'] as String;
      expect(words.countMadeUp(text), c['madeUp'] as int, reason: text);
      expect(words.countWords(text), c['words'] as int, reason: text);
    }
  });
}