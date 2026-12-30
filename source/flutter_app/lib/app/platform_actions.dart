import 'dart:io' show Process;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

/// Opens the OS microphone settings.
class PlatformActions {
  const PlatformActions();

  static const microphoneSettingsUri = 'ms-settings:privacy-microphone';

  /// Same channel as lib/audio/output_route.dart; MainActivity.kt also answers
  /// 'openAppSettings' on it.
  static const _androidChannel = MethodChannel('khmer_translator/audio_route');

  /// True when [openMicrophoneSettings] can open something on this platform.
  bool get canOpenMicrophoneSettings =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.windows || defaultTargetPlatform == TargetPlatform.android);

  /// Label for the banner button that calls [openMicrophoneSettings].
  String get microphoneSettingsLabel =>
      defaultTargetPlatform == TargetPlatform.windows ? 'Open Windows Settings' : 'Open Settings';

  /// Windows: Privacy & security › Microphone. Android: this app's info page.
  Future<bool> openMicrophoneSettings() async {
    if (kIsWeb) return false;
    switch (defaultTargetPlatform) {
      case TargetPlatform.windows:
        try {
          if (await launchUrl(Uri.parse(microphoneSettingsUri))) return true;
        } catch (e) {
          debugPrint('launchUrl(ms-settings) failed: $e');
        }
        try {
          await Process.start('explorer.exe', [microphoneSettingsUri]);
          return true;
        } catch (e) {
          debugPrint('explorer.exe ms-settings failed: $e');
          return false;
        }
      case TargetPlatform.android:
        try {
          return await _androidChannel.invokeMethod<bool>('openAppSettings') ?? false;
        } catch (e) {
          debugPrint('openAppSettings failed: $e');
          return false;
        }
      default:
        return false;
    }
  }
}
