import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/ondevice/krama_asr.dart';
import 'package:khmer_translator/ai/ondevice/sota_asr.dart';

/// Tokens: id 0 is blank, 1 pad, 2 unknown, 4095 end-of-text; the real
/// tokens live at 3..6.
const _tokensJson = '["▁","▁","▁","a","b","c","d"]';

/// Fake model returning [ids] with the given per-frame probabilities.
KramaModel modelFrom(List<int> ids, {List<double>? probs}) {
  return (samples) async => (
        ids: ids,
        probs: probs ?? List<double>.filled(ids.length, 1.0),
        heard: null,
        careful: null,
      );
}

/// Khmer letters for the tests: \u1798 = kha, \u1793 = nyu, \u1791 = dy.
void main() {
  group('KramaAsr.transcribe', () {
    test('CTC collapses equal neighbours', () async {
      final asr = KramaAsr(_tokensJson, modelFrom([3, 3, 4, 5]));
      final heard = await asr.transcribe(Float32List(16000));
      expect(heard.text, 'abc');
      expect(heard.confidence, 1.0);
    });

    test('a blank between equal ids keeps them apart', () async {
      final asr = KramaAsr(_tokensJson, modelFrom([3, 0, 3]));
      final heard = await asr.transcribe(Float32List(16000));
      expect(heard.text, 'aa');
    });

    test('special ids 0, 1, 2 and 4095 are never printed', () async {
      final asr = KramaAsr(_tokensJson, modelFrom([1, 2, 4095, 3, 0, 4095, 4]));
      final heard = await asr.transcribe(Float32List(16000));
      expect(heard.text, 'ab');
    });

    test('the careful text is kept beside the quick one', () async {
      final asr = KramaAsr(
          _tokensJson,
          (_) async =>
              (ids: [3, 4], probs: [1.0, 1.0], heard: null, careful: [1, 3, 5, 4095]));
      final heard = await asr.transcribe(Float32List(16000));
      expect(heard.text, 'ab');
      expect(heard.parts.single.text, 'ab');
      expect(heard.parts.single.careful, 'ac');
    });

    test('confidence is the mean of the written tokens\' peak probabilities',
        () async {
      // Runs: 3 (peaks 0.4, 0.8), 0 (blank), 4 (0.5).
      final asr = KramaAsr(_tokensJson, modelFrom([3, 3, 0, 4], probs: [0.4, 0.8, 0.9, 0.5]));
      final heard = await asr.transcribe(Float32List(16000));
      expect(heard.text, 'ab');
      expect(heard.confidence, closeTo((0.8 + 0.5) / 2, 1e-9));
    });

    test('nothing written gives confidence 1 and empty text', () async {
      final asr = KramaAsr(_tokensJson, modelFrom([0, 0, 0]));
      final heard = await asr.transcribe(Float32List(16000));
      expect(heard.text, '');
      expect(heard.confidence, 1.0);
    });

    test('several parts join their texts and average confidence by token count',
        () async {
      // 20 s of audio: splitAtQuiet cuts it into two parts.
      final asr = KramaAsr(_tokensJson, (samples) async {
        if (samples.length < 16000 * 10) {
          // First part: two tokens, mean confidence 1.0.
          return (ids: [3, 4], probs: [1.0, 1.0], heard: null, careful: null);
        }
        // Second part: one token, confidence 0.5.
        return (ids: [5], probs: [0.5], heard: null, careful: null);
      });
      final heard = await asr.transcribe(Float32List(16000 * 20));
      expect(heard.text, 'abc');
      expect(heard.confidence, closeTo((1.0 + 1.0 + 0.5) / 3, 1e-9));
    });
  });

  group('unclearScore', () {
    test('equal texts with a sure listener score 0', () {
      const sota = Hearing('\u1798\u1793\u1791', 0.9);
      const krama = Hearing('\u1798\u1793\u1791', 1.0);
      expect(unclearScore(sota, krama), 0.0);
    });

    test('whitespace and punctuation are ignored', () {
      const sota = Hearing('\u1798\u1793\u1791 \u1798\u17b6\u1793', 0.9);
      const krama = Hearing('\u1798\u1793\u1791\u17d4\u200b\u1798\u17b6\u1793,', 1.0);
      expect(unclearScore(sota, krama), 0.0);
    });

    test('different texts score the letter distance plus the doubt', () {
      // "abc" vs "abd": 1 wrong letter of 3.
      const sota = Hearing('abc', 0.9);
      const krama = Hearing('abd', 0.8);
      expect(unclearScore(sota, krama), closeTo(1 / 3 + 0.2, 1e-9));
    });

    test('an empty listener text scores 1 plus the doubt', () {
      const sota = Hearing('abc', 0.9);
      const krama = Hearing('', 0.5);
      expect(unclearScore(sota, krama), closeTo(1.0 + 0.5, 1e-9));
    });

    test('both empty scores 0', () {
      const sota = Hearing('', 1.0);
      const krama = Hearing('', 1.0);
      expect(unclearScore(sota, krama), 0.0);
    });

    test('the threshold sits between agreeing and disagreeing listeners', () {
      const agree = Hearing('abc', 0.9);
      const agreeKrama = Hearing('abc', 0.9);
      const disagree = Hearing('abc', 0.9);
      const disagreeKrama = Hearing('xyz', 0.9);
      expect(unclearScore(agree, agreeKrama), lessThan(kUnclearAbove));
      expect(unclearScore(disagree, disagreeKrama), greaterThan(kUnclearAbove));
    });
  });
}
