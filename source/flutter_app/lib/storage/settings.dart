import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// SharedPreferences keys.
abstract final class SettingsKey {
  static const speakAloud = 'speakAloud';
  static const announceSpeaker = 'announceSpeaker';
  static const speakOnSpeaker = 'speakOnPhoneSpeaker';
  static const speakFaceToFace = 'speakFaceToFace';
  static const khmerWithHeadphones = 'khmerWithHeadphones';
  static const showKhmer = 'showKhmer';
  static const speechRate = 'speechRate';
  static const sensitivity = 'sensitivity';
  static const meVoiceTipShown = 'meVoiceTipShown';
  static const keepSound = 'keepSound';
  static const faceToFace = 'faceToFace';
}

/// User preferences, persisted in SharedPreferences. Setters save and notify.
class AppSettings extends ChangeNotifier {
  AppSettings._(this._prefs)
      : _speakAloud = _prefs?.getBool(SettingsKey.speakAloud) ?? true,
        _announceSpeaker = _prefs?.getBool(SettingsKey.announceSpeaker) ?? true,
        _speakOnSpeaker = _prefs?.getBool(SettingsKey.speakOnSpeaker) ?? false,
        _speakFaceToFace = _prefs?.getBool(SettingsKey.speakFaceToFace) ?? true,
        _khmerWithHeadphones = _prefs?.getBool(SettingsKey.khmerWithHeadphones) ?? true,
        _showKhmer = _prefs?.getBool(SettingsKey.showKhmer) ?? true,
        _speechRate = _clamp01(_prefs?.getDouble(SettingsKey.speechRate) ?? 0.5),
        _sensitivity = _clamp01(_prefs?.getDouble(SettingsKey.sensitivity) ?? 0.5),
        _meVoiceTipShown = _prefs?.getBool(SettingsKey.meVoiceTipShown) ?? false,
        _keepSound = _prefs?.getBool(SettingsKey.keepSound) ?? false,
        _faceToFace = _prefs?.getBool(SettingsKey.faceToFace) ?? false;

  /// Settings that are not persisted (tests, or if SharedPreferences fails).
  AppSettings.inMemory() : this._(null);

  static Future<AppSettings> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // Until the split screen got its own switch, one switch covered both screens.
      // The regular screen starts silent; from then on the user's choice is kept.
      if (!prefs.containsKey(SettingsKey.speakFaceToFace)) {
        await prefs.remove(SettingsKey.speakOnSpeaker);
        await prefs.setBool(SettingsKey.speakFaceToFace, true);
      }
      return AppSettings._(prefs);
    } catch (e) {
      debugPrint('AppSettings: SharedPreferences unavailable ($e); using defaults.');
      return AppSettings.inMemory();
    }
  }

  final SharedPreferences? _prefs;

  bool _speakAloud;
  bool _announceSpeaker;
  bool _speakOnSpeaker;
  bool _speakFaceToFace;
  bool _khmerWithHeadphones;
  bool _showKhmer;
  double _speechRate;
  double _sensitivity;
  bool _meVoiceTipShown;
  bool _keepSound;
  bool _faceToFace;

  static double _clamp01(double v) => v.isFinite ? v.clamp(0.0, 1.0) : 0.5;

  bool get speakAloud => _speakAloud;
  set speakAloud(bool value) => _setBool(SettingsKey.speakAloud, value, _speakAloud, (v) => _speakAloud = v);

  bool get announceSpeaker => _announceSpeaker;
  set announceSpeaker(bool value) =>
      _setBool(SettingsKey.announceSpeaker, value, _announceSpeaker, (v) => _announceSpeaker = v);

  /// On the regular screen, speak translations through the built-in speaker too (not only
  /// headphones). The split screen has [speakFaceToFace].
  bool get speakOnSpeaker => _speakOnSpeaker;
  set speakOnSpeaker(bool value) =>
      _setBool(SettingsKey.speakOnSpeaker, value, _speakOnSpeaker, (v) => _speakOnSpeaker = v);

  /// Speak translations through the built-in speaker in the face-to-face view.
  bool get speakFaceToFace => _speakFaceToFace;
  set speakFaceToFace(bool value) =>
      _setBool(SettingsKey.speakFaceToFace, value, _speakFaceToFace, (v) => _speakFaceToFace = v);

  /// With headphones connected, speak Khmer translations on the tablet's own
  /// speaker for the others in the room.
  bool get khmerWithHeadphones => _khmerWithHeadphones;
  set khmerWithHeadphones(bool value) =>
      _setBool(SettingsKey.khmerWithHeadphones, value, _khmerWithHeadphones, (v) => _khmerWithHeadphones = v);

  bool get showKhmer => _showKhmer;
  set showKhmer(bool value) => _setBool(SettingsKey.showKhmer, value, _showKhmer, (v) => _showKhmer = v);

  /// 0..1 slider value; 0.5 = the platform's normal speed (see Narrator).
  double get speechRate => _speechRate;
  set speechRate(double value) {
    final v = _clamp01(value);
    if (v == _speechRate) return;
    _speechRate = v;
    _prefs?.setDouble(SettingsKey.speechRate, v);
    notifyListeners();
  }

  /// 0..1, higher = triggers on quieter speech.
  double get sensitivity => _sensitivity;
  set sensitivity(double value) {
    final v = _clamp01(value);
    if (v == _sensitivity) return;
    _sensitivity = v;
    _prefs?.setDouble(SettingsKey.sensitivity, v);
    notifyListeners();
  }

  /// The "teach the app your voice" tip was shown (once per install).
  bool get meVoiceTipShown => _meVoiceTipShown;
  set meVoiceTipShown(bool value) =>
      _setBool(SettingsKey.meVoiceTipShown, value, _meVoiceTipShown, (v) => _meVoiceTipShown = v);

  /// Keep the sound clip of every shown line on the device until the
  /// conversation is cleared.
  bool get keepSound => _keepSound;
  set keepSound(bool value) => _setBool(SettingsKey.keepSound, value, _keepSound, (v) => _keepSound = v);

  /// Show the view for two people sitting across from each other.
  bool get faceToFace => _faceToFace;
  set faceToFace(bool value) => _setBool(SettingsKey.faceToFace, value, _faceToFace, (v) => _faceToFace = v);

  void _setBool(String key, bool value, bool current, void Function(bool) assign) {
    if (value == current) return;
    assign(value);
    _prefs?.setBool(key, value);
    notifyListeners();
  }
}
