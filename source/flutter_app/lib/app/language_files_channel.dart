import 'package:flutter/services.dart';

/// Talks to the native LanguageFiles.kt on Android (see LanguageFilesScreen).
class LanguageFilesChannel {
  static const MethodChannel _methods =
      MethodChannel('khmer_translator/language_files');
  static const EventChannel _events =
      EventChannel('khmer_translator/language_files_events');

  /// Opens the system file picker. Answers with the display names of the
  /// chosen zips once they are unpacked, or null when the picker was
  /// cancelled. Throws a PlatformException with code busy,
  /// not_language_files, space, damaged or failed when it goes wrong.
  Future<List<String>?> pick() async {
    final names = await _methods.invokeMethod<List<Object?>>('pick');
    return names?.map((e) => e.toString()).toList();
  }

  /// True when the APK carries the built-in language files and they are not
  /// unpacked yet. Answers false when the APK has no such entry.
  Future<bool> builtInNeeded() async =>
      await _methods.invokeMethod<bool>('builtInNeeded') ?? false;

  /// Unpacks the language files built into the APK. Answers with null once
  /// they are in place. Throws a PlatformException with code busy,
  /// not_language_files, space, damaged or failed when it goes wrong.
  Future<void> unpackBuiltIn() => _methods.invokeMethod<void>('unpackBuiltIn');

  /// Restarts the app so the new models are loaded.
  Future<void> restart() => _methods.invokeMethod<void>('restart');

  /// Progress while unpacking: bytes done and total of the current zip.
  Stream<({int done, int total})> progress() {
    return _events.receiveBroadcastStream().map((event) {
      final map = Map<dynamic, dynamic>.from(event as Map);
      return (
        done: (map['done'] as num).toInt(),
        total: (map['total'] as num).toInt(),
      );
    });
  }
}