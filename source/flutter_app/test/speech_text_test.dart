import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/tts/speech_text.dart';

void main() {
  test('numbers become Khmer words', () {
    expect(khmerNumberWords(0), 'សូន្យ');
    expect(khmerNumberWords(16), 'ដប់ប្រាំមួយ');
    expect(khmerNumberWords(125), 'មួយរយម្ភៃប្រាំ');
    expect(khmerNumberWords(2026), 'ពីរពាន់ម្ភៃប្រាំមួយ');
    expect(khmerNumberWords(16000000), 'ដប់ប្រាំមួយលាន');
    expect(speechParts('៤ ឆ្នាំ', khmer: true), [(text: 'បួន ឆ្នាំ', khmer: true)]);
    expect(speechParts('50%', khmer: true), [(text: 'ហាសិប ភាគរយ', khmer: true)]);
    expect(speechParts('012', khmer: true), [(text: 'សូន្យ មួយ ពីរ', khmer: true)]);
  });

  test('Latin names go to the English voice', () {
    expect(speechParts('លោក Miller និយាយ', khmer: true), [
      (text: 'លោក', khmer: true),
      (text: 'Miller', khmer: false),
      (text: 'និយាយ', khmer: true),
    ]);
  });

  test('sentences are separate and punctuation alone is dropped', () {
    expect(speechParts('បាទ។ ទេ។', khmer: true), [
      (text: 'បាទ', khmer: true),
      (text: 'ទេ', khmer: true),
    ]);
    expect(speechParts('Hello. How are you?', khmer: false), [
      (text: 'Hello.', khmer: false),
      (text: 'How are you?', khmer: false),
    ]);
    expect(speechParts(' ... ', khmer: false), isEmpty);
    expect(speechParts('។ "', khmer: true), isEmpty);
  });
}
