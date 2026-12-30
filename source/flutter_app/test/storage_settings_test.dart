import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/storage/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('an older version\'s Read aloud is turned off once, then the choice is kept', () async {
    SharedPreferences.setMockInitialValues({SettingsKey.speakOnSpeaker: true});
    final first = await AppSettings.load();
    expect(first.speakOnSpeaker, isFalse);
    expect(first.speakFaceToFace, isTrue);

    first.speakOnSpeaker = true;
    first.speakFaceToFace = false;
    final second = await AppSettings.load();
    expect(second.speakOnSpeaker, isTrue);
    expect(second.speakFaceToFace, isFalse);
  });
}
