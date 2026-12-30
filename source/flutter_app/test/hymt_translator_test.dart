import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/ondevice/hymt_translator.dart';
import 'package:khmer_translator/ai/ondevice/translator.dart';

const String _toEnglish =
    'Translate the following text into English. Note that you should '
    '**only output the translated result without any additional '
    'explanation**:\n\n';
const String _toKhmer =
    'Translate the following text into Khmer. Note that you should '
    '**only output the translated result without any additional '
    'explanation**:\n\n';

/// A HyMtModel that feeds the pieces given for each call, in order.
class _Fake implements HyMtModel {
  _Fake(this._plans);

  final List<List<Uint8List>> _plans;
  final instructions = <String>[];
  final texts = <String>[];

  @override
  Future<void> run(
    String instruction,
    String text, {
    required bool Function(Uint8List piece) onPiece,
    bool Function()? isCancelled,
  }) async {
    instructions.add(instruction);
    texts.add(text);
    final pieces = _plans[instructions.length - 1];
    for (final piece in pieces) {
      if (isCancelled != null && isCancelled()) {
        throw const TranslationCancelled();
      }
      if (!onPiece(piece)) return;
    }
  }
}

Uint8List _bytes(String text) => Uint8List.fromList(utf8.encode(text));

void main() {
  test('the Khmer to English instruction is exact', () async {
    final fake = _Fake([[_bytes('Hello.')]]);
    final result = await HyMtTranslator(fake).translate('\u1780\u1798\u17d2\u1793\u17b6\u17c6\u1780');
    expect(fake.instructions, [_toEnglish]);
    expect(result, 'Hello.');
  });

  test('the English to Khmer instruction is exact', () async {
    final fake = _Fake([[_bytes('\u1780\u1798\u17d2\u1793\u17b6\u17c6\u1780')]]);
    await HyMtTranslator(fake).translateToKhmer('Hello.');
    expect(fake.instructions, [_toKhmer]);
  });

  test('our own model gets the short instructions, without invisible letters', () async {
    final fake = _Fake([[_bytes('Hello.')], [_bytes('\u1780')]]);
    final translator = HyMtTranslator(fake, shortInstruction: true);
    await translator.translate('\u1780\u200B\u1781\u200C\uFEFF');
    await translator.translateToKhmer('Hello.');
    expect(fake.instructions, ['Translate to English:\n\n', 'Translate to Khmer:\n\n']);
    expect(fake.texts, ['\u1780\u1781', 'Hello.']);
  });

  test('the full model gets the text as it is', () async {
    final fake = _Fake([[_bytes('Hello.')]]);
    await HyMtTranslator(fake).translate('\u1780\u200B\u1781');
    expect(fake.texts, ['\u1780\u200B\u1781']);
  });

  test('empty text returns empty without calling the model', () async {
    final fake = _Fake([[]]);
    expect(await HyMtTranslator(fake).translate('\u200B  \n'), '');
    expect(await HyMtTranslator(fake).translateToKhmer('\u200B'), '');
    expect(fake.instructions, isEmpty);
  });

  test('a letter split over two pieces decodes to the whole letter', () async {
    final all = utf8.encode('\u1780\u1781');
    final fake = _Fake([
      [
        Uint8List.fromList([all[0]]),
        Uint8List.fromList(all.sublist(1)),
      ],
    ]);
    expect(await HyMtTranslator(fake).translate('\u1780\u1781'), '\u1780\u1781');
  });

  test('onPartial only grows with whole letters', () async {
    final all = utf8.encode('\u1780\u1781');
    final fake = _Fake([
      [
        Uint8List.fromList(all.sublist(0, 2)),
        Uint8List.fromList(all.sublist(2, 3)),
        Uint8List.fromList(all.sublist(3, 6)),
      ],
    ]);
    final partials = <String>[];
    await HyMtTranslator(fake).translate('\u1780\u1781', onPartial: partials.add);
    expect(partials, ['\u1780', '\u1780\u1781']);
  });

  test('cancel passes TranslationCancelled on', () async {
    final fake = _Fake([[_bytes('Hello.')]]);
    expect(
      () => HyMtTranslator(fake).translate('\u1780\u1798\u17d2\u1793\u17b6\u17c6\u1780',
          isCancelled: () => true),
      throwsA(isA<TranslationCancelled>()),
    );
  });

  test('a repeated block is cut to a single copy', () async {
    // One block of two pieces repeated eight times: sixteen pieces.
    final block = [_bytes('\u1780'), _bytes('a')];
    final pieces = <Uint8List>[
      for (var i = 0; i < 8; i++) ...block,
    ];
    final fake = _Fake([pieces]);
    expect(await HyMtTranslator(fake).translate('\u1780\u1780\u1780'), '\u1780a');
  });

  test('a normal sentence with a word said twice is not cut', () async {
    final words = [
      'The ', 'quick ', 'brown ', 'fox ', 'The ', 'quick ', 'brown ', 'fox ',
      'jumps ', 'over ', 'the ', 'lazy ', 'dog ', 'and ', 'runs ', 'away',
    ];
    final fake = _Fake([
      [for (final word in words) _bytes(word)],
    ]);
    expect(
      await HyMtTranslator(fake).translate('\u1780\u1798\u17d2\u1793\u17b6\u17c6\u1780'),
      'The quick brown fox The quick brown fox jumps over the lazy dog and runs away',
    );
  });

  test('a stuck tail keeps the earlier pieces plus one block', () async {
    // 20 different pieces, then a 2-piece block repeated eight times.
    final head = [for (var i = 0; i < 20; i++) _bytes('w$i ')];
    final block = [_bytes('ha'), _bytes('ha ')];
    final pieces = [...head, for (var i = 0; i < 8; i++) ...block];
    final fake = _Fake([pieces]);
    expect(
      await HyMtTranslator(fake).translate('\u1780\u1780\u1780'),
      [...head, ...block].map((b) => utf8.decode(b)).join().trim(),
    );
  });

  test('a one-piece block repeated sixteen times is cut to one copy', () async {
    final head = [for (var i = 0; i < 20; i++) _bytes('w$i ')];
    final pieces = [...head, for (var i = 0; i < 16; i++) _bytes('ha')];
    final fake = _Fake([pieces]);
    expect(
      await HyMtTranslator(fake).translate('\u1780\u1780\u1780'),
      '${head.map((b) => utf8.decode(b)).join()}ha',
    );
  });

  test('a block repeated only three times is left alone', () async {
    final head = [for (var i = 0; i < 20; i++) _bytes('w$i ')];
    final block = [_bytes('ha'), _bytes('ha ')];
    final pieces = [...head, for (var i = 0; i < 3; i++) ...block];
    final fake = _Fake([pieces]);
    expect(
      await HyMtTranslator(fake).translate('\u1780\u1780\u1780'),
      pieces.map((b) => utf8.decode(b)).join().trim(),
    );
  });

  test('two English sentences are two calls joined by a space', () async {
    final fake = _Fake([
      [_bytes('\u1780\u1798\u17d2\u1793\u17b6\u17c6\u1780')],
      [_bytes('\u179b\u17b6\u17c2')],
    ]);
    expect(
      await HyMtTranslator(fake).translateToKhmer('Hello there. How are you?'),
      '\u1780\u1798\u17d2\u1793\u17b6\u17c6\u1780 \u179b\u17b6\u17c2',
    );
    expect(fake.texts, ['Hello there.', 'How are you?']);
    expect(fake.instructions, everyElement(_toKhmer));
  });

  test('translateToKhmer partials grow and include the first sentence', () async {
    final fake = _Fake([
      [_bytes('\u1780\u1798\u17d2\u1793\u17b6\u17c6\u1780')],
      [_bytes('\u179b\u17b6\u17c2')],
    ]);
    final partials = <String>[];
    final result = await HyMtTranslator(fake)
        .translateToKhmer('Hello there. How are you?', onPartial: partials.add);
    expect(result, '\u1780\u1798\u17d2\u1793\u17b6\u17c6\u1780 \u179b\u17b6\u17c2');
    expect(partials, [
      '\u1780\u1798\u17d2\u1793\u17b6\u17c6\u1780',
      '\u1780\u1798\u17d2\u1793\u17b6\u17c6\u1780 \u179b\u17b6\u17c2',
    ]);
  });

  test('translateToKhmer cancel between sentences throws TranslationCancelled',
      () async {
    final fake = _Fake([
      [_bytes('\u1780\u1798\u17d2\u1793\u17b6\u17c6\u1780')],
      [_bytes('\u179b\u17b6\u17c2')],
    ]);
    var sentences = 0;
    expect(
      () => HyMtTranslator(fake).translateToKhmer('Hello there. How are you?',
          isCancelled: () => ++sentences > 1),
      throwsA(isA<TranslationCancelled>()),
    );
    expect(fake.texts, ['Hello there.']); // the second sentence never ran
  });
}