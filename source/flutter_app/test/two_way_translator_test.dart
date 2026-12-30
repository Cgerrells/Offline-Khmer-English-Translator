import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/ondevice/translator.dart';

class _Named implements Translator {
  _Named(this.name);
  final String name;

  @override
  Future<String> translate(String khmer,
      {void Function(String soFar)? onPartial, bool Function()? isCancelled}) async {
    onPartial?.call('$name so far');
    if (isCancelled?.call() ?? false) throw const TranslationCancelled();
    return '$name to English: $khmer';
  }

  @override
  Future<String> translateToKhmer(String english,
      {void Function(String soFar)? onPartial, bool Function()? isCancelled}) async {
    onPartial?.call('$name so far');
    if (isCancelled?.call() ?? false) throw const TranslationCancelled();
    return '$name to Khmer: $english';
  }
}

void main() {
  final both = TwoWayTranslator(toEnglish: _Named('one'), toKhmer: _Named('two'));

  test('each direction goes to its own translator, with its progress', () async {
    final seen = <String>[];
    expect(await both.translate('a', onPartial: seen.add), 'one to English: a');
    expect(await both.translateToKhmer('b', onPartial: seen.add), 'two to Khmer: b');
    expect(seen, ['one so far', 'two so far']);
  });

  test('in a hurry the faster one does both', () async {
    var hot = true;
    final t = TwoWayTranslator(toEnglish: _Named('one'), toKhmer: _Named('two'), hurry: () => hot);
    expect(await t.translate('a'), 'two to English: a');
    hot = false;
    expect(await t.translate('a'), 'one to English: a');
  });

  test('cancelling reaches both', () async {
    await expectLater(both.translate('a', isCancelled: () => true),
        throwsA(isA<TranslationCancelled>()));
    await expectLater(both.translateToKhmer('b', isCancelled: () => true),
        throwsA(isA<TranslationCancelled>()));
  });
}
