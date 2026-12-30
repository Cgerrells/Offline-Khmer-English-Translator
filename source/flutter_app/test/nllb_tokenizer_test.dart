import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/ondevice/nllb_tokenizer.dart';

void main() {
  late NllbTokenizer tokenizer;
  late List<Map<String, dynamic>> cases;

  final nllbDir = Platform.environment['NLLB_DIR'] ??
      'C:/Users/you/khmer-models/nllb';
  final tokenizerPath = '$nllbDir/tokenizer.json';
  final fixturesPath = 'test/fixtures/nllb_tokenizer_cases.json';

  // The 17 MB tokenizer is not in the repository, so the build server skips these.
  final skip = File(tokenizerPath).existsSync() ? null : 'tokenizer.json not found';

  setUpAll(() {
    if (!File(tokenizerPath).existsSync()) {
      return;
    }
    tokenizer = NllbTokenizer.fromJson(File(tokenizerPath).readAsStringSync());
    cases = (jsonDecode(File(fixturesPath).readAsStringSync()) as List)
        .cast<Map<String, dynamic>>();
  });

  test('fixtures encode exactly', () {
    for (var i = 0; i < cases.length; i++) {
      final c = cases[i];
      final got = tokenizer.encode(c['text'] as String);
      final want = (c['ids'] as List).cast<int>();
      if (got.length != want.length ||
          !List.generate(got.length, (j) => got[j] == want[j]).every((b) => b)) {
        var pos = 0;
        while (pos < got.length && pos < want.length && got[pos] == want[pos]) {
          pos++;
        }
        fail('Case $i differs at position $pos: got ${got.length} ids, '
            'want ${want.length} ids');
      }
    }
  }, skip: skip);

  test('decode(encode(x)) == x', () {
    const x = 'The quick brown fox jumps over the lazy dog.';
    expect(tokenizer.decode(tokenizer.encode(x)), x);
  }, skip: skip);

  test('encode defaults to khmer source id and accepts english', () {
    // Default: source token is khmer.
    expect(tokenizer.encode('hello').first, NllbTokenizer.khmerId);
    // Explicit english source id is used as the first token.
    expect(tokenizer.encode('hello', sourceLangId: NllbTokenizer.englishId).first,
        NllbTokenizer.englishId);
    // Everything after the source token is identical.
    expect(
      tokenizer.encode('hello', sourceLangId: NllbTokenizer.englishId).sublist(1),
      tokenizer.encode('hello').sublist(1),
    );
  }, skip: skip);
}
