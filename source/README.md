# Source code

The source code of Khmer Translator, under the [GNU GPL v3](../LICENSE). It is a copy of the version in the latest release.

| Folder | What's in it |
|---|---|
| `flutter_app/lib` | The app, in Dart: listening, translating, speaking and the screens |
| `flutter_app/android` | Kotlin and C++ parts: sound, first-start setup, llama.cpp |
| `flutter_app/test` | Tests |
| `tools` | How the models were converted, shrunk, trained and tested, and how a release is packed |

## Build it

You need Flutter 3.50.3 and the Android SDK with NDK. llama.cpp is downloaded during the build.

```sh
cd flutter_app
flutter pub get
flutter test
flutter build apk --release --target-platform android-arm64
```

That app has no language files yet. When you open it, it asks for them: choose `assets/language-files.zip`, which you can take out of a released APK with any zip program. To build them into the app instead, as the releases do, see `tools/make_release_apk.py`. You sign with your own key, so Android won't install your build over a released one.

The paths in `tools` are from the author's computers; change them to yours. The training data isn't included.

## Parts by others

The build uses sherpa-onnx (Apache-2.0, containing eSpeak NG, GPL v3), ONNX Runtime (MIT), flutter_onnxruntime and llama.cpp (MIT). Their sources are on their own pages, linked in [CREDITS.md](../CREDITS.md). The exact versions are in `flutter_app/pubspec.lock` and `flutter_app/android/app/src/main/cpp/CMakeLists.txt`.
