import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';

import 'speech_engine.dart';

/// Speaks English translations, one at a time, in a per-speaker voice.
/// Reads translations aloud, on top of flutter_tts.
///
/// flutter_tts flushes on Android and ignores/interrupts on Windows when `speak` is
/// called while talking, so the queue is kept here and each line waits for the
/// completion/cancel callback before the next one starts.
///
/// `awaitSpeakCompletion` is deliberately NOT used: in flutter_tts 4.2.5's Windows
/// plugin, `stop()` with it enabled calls `Success` on an already-consumed (null)
/// result and crashes when nothing is being spoken.
class Narrator extends ChangeNotifier {
  Narrator({FlutterTts? tts, this._engine}) : _injectedTts = tts;

  final FlutterTts? _injectedTts;
  FlutterTts? _tts;

  /// Optional engine for tablets without a system text-to-speech service (also Khmer).
  final SpeechEngine? _engine;

  bool _isSpeaking = false;
  bool get isSpeaking => _isSpeaking;

  /// True when the line being spoken now was started with `onTabletSpeaker`.
  bool _onTabletSpeaker = false;
  bool get isSpeakingOnTabletSpeaker => _onTabletSpeaker;

  /// 0..1 slider value; 0.5 = normal speed. Mapped per platform in [_platformRate].
  double rate = 0.5;

  final List<_Line> _queue = [];
  bool _running = false;
  int _generation = 0;
  Future<void>? _initFuture;
  bool _disposed = false;

  /// Completed by the plugin's completion / cancel / error callbacks.
  Completer<void>? _utteranceDone;

  List<Map<String, String>> _voices = const [];
  String? _currentVoiceKey;
  double? _currentPitch;
  double? _currentRate;

  /// When speakers outnumber voices, later speakers reuse voices at a different pitch.
  static const _pitchSteps = <double>[1.0, 0.88, 1.12];

  /// Without any listed voice, vary the pitch of the default English voice instead.
  static const _fallbackPitches = <double>[1.0, 0.82, 1.18, 0.92, 1.08, 0.75, 1.25];

  /// Picks the English voices (distinct per voiceIndex). Safe to call more than once.
  Future<void> init() => _initFuture ??= _init();

  Future<void> _init() async {
    final engine = _engine;
    if (engine != null) {
      try {
        await engine.load();
      } catch (e) {
        debugPrint('Narrator: engine load failed: $e');
      }
    }
    final tts = _injectedTts ?? FlutterTts();
    _tts = tts;
    tts.setCompletionHandler(_finishUtterance);
    tts.setCancelHandler(_finishUtterance);
    tts.setErrorHandler((_) => _finishUtterance());
    try {
      await tts.awaitSpeakCompletion(false);
    } catch (_) {}
    try {
      await tts.setLanguage('en-US');
    } catch (_) {}
    try {
      final raw = await tts.getVoices;
      _voices = rankEnglishVoices(raw);
    } catch (e) {
      debugPrint('Narrator: getVoices failed: $e');
      _voices = const [];
    }
  }

  /// Queues [text]; spoken after anything already queued. [onDone] runs when that line has
  /// finished (or timed out); not if it is dropped by [stop] first.
  ///
  /// Uses the [SpeechEngine] when it can speak the language ([khmer]); otherwise English
  /// goes through flutter_tts and Khmer is skipped (its [onDone] still runs).
  /// [onTabletSpeaker] forces the built-in speaker on the engine.
  Future<void> speak(String text, int voiceIndex,
      {VoidCallback? onDone, bool khmer = false, bool onTabletSpeaker = false}) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty || _disposed) return;
    _queue.add(_Line(trimmed, voiceIndex, onDone, khmer: khmer, onTabletSpeaker: onTabletSpeaker));
    _setSpeaking(true);
    if (!_running) {
      _running = true;
      unawaited(_run(_generation));
    }
  }

  /// Whether this narrator can speak [khmer] aloud: the engine has a voice for it, or
  /// (English only) flutter_tts lists at least one voice.
  bool canSpeak({required bool khmer}) {
    final engine = _engine;
    if (engine != null && engine.canSpeak(khmer: khmer)) return true;
    return !khmer && _voices.isNotEmpty;
  }

  /// Stops immediately and drops everything queued.
  Future<void> stop() async {
    _generation++;
    _queue.clear();
    _running = false;
    _setSpeaking(false);
    _setTabletSpeaker(false);
    // Everything up to the first await must belong to the old line: a new one may be
    // queued right after this call.
    final tts = _tts;
    final talking = _utteranceDone != null;
    _finishUtterance();
    try {
      await _engine?.stop();
    } catch (_) {}
    if (tts != null && talking) {
      try {
        await tts.stop();
      } catch (_) {}
    }
  }

  void _finishUtterance() {
    final done = _utteranceDone;
    _utteranceDone = null;
    if (done != null && !done.isCompleted) done.complete();
  }

  Future<void> _run(int gen) async {
    await init();
    final tts = _tts;
    while (gen == _generation && _queue.isNotEmpty && (tts != null || _engine != null)) {
      final line = _queue.removeAt(0);
      _setTabletSpeaker(line.onTabletSpeaker);
      final engine = _engine;
      if (engine != null && engine.canSpeak(khmer: line.khmer)) {
        try {
          await engine.speak(
            line.text,
            khmer: line.khmer,
            speed: speedMultiplierFor(rate),
            onTabletSpeaker: line.onTabletSpeaker,
          );
        } catch (e) {
          debugPrint('Narrator: engine speak failed: $e');
        }
        if (gen != _generation) break;
        line.onDone?.call();
      } else if (tts != null) {
        if (line.khmer) {
          // No engine voice for Khmer: skip the line, but its onDone still runs.
          line.onDone?.call();
        } else {
          try {
            await _applyVoice(tts, line.voiceIndex);
            final r = _platformRate(rate);
            if (r != _currentRate) {
              await tts.setSpeechRate(r);
              _currentRate = r;
            }
            if (gen != _generation) break;
            final done = Completer<void>();
            _utteranceDone = done;
            final started = await tts.speak(line.text);
            if (started == 1 || started == true) {
              // Guard against a lost completion callback: never block the queue forever.
              await done.future.timeout(_maxDuration(line.text), onTimeout: () {});
            }
            if (identical(_utteranceDone, done)) _utteranceDone = null;
            if (gen == _generation) line.onDone?.call();
          } catch (e) {
            debugPrint('Narrator: speak failed: $e');
            _utteranceDone = null;
          }
        }
      }
      if (gen != _generation) break;
      // Small gap between lines (postUtteranceDelay in the Swift app).
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    if (gen == _generation) {
      _running = false;
      _setSpeaking(_queue.isNotEmpty);
      if (_queue.isNotEmpty) {
        _running = true;
        unawaited(_run(gen));
      }
    }
  }

  Future<void> _applyVoice(FlutterTts tts, int voiceIndex) async {
    double pitch;
    if (_voices.isEmpty) {
      final n = _fallbackPitches.length;
      pitch = _fallbackPitches[((voiceIndex % n) + n) % n];
    } else {
      final count = _voices.length;
      final index = ((voiceIndex % count) + count) % count;
      final voice = _voices[index];
      final key = '${voice['name']}|${voice['locale']}';
      if (key != _currentVoiceKey) {
        await tts.setVoice({'name': voice['name']!, 'locale': voice['locale']!});
        _currentVoiceKey = key;
      }
      final cycle = (voiceIndex < 0 ? 0 : voiceIndex ~/ count) % _pitchSteps.length;
      pitch = _pitchSteps[cycle];
    }
    if (pitch != _currentPitch) {
      await tts.setPitch(pitch);
      _currentPitch = pitch;
    }
  }

  Duration _maxDuration(String text) =>
      Duration(seconds: 8 + (text.length / 6).ceil());

  /// Speed multiplier for the 0..1 slider: 0 → 0.6×, 0.5 → 1.0×, 1 → 1.6×.
  @visibleForTesting
  static double speedMultiplierFor(double slider) {
    final s = slider.isFinite ? slider.clamp(0.0, 1.0) : 0.5;
    return s < 0.5 ? 0.6 + s * 0.8 : 1.0 + (s - 0.5) * 1.2;
  }

  /// Maps the 0..1 slider (0.5 = normal) to the value flutter_tts expects.
  ///
  /// First to a speed multiplier (see [speedMultiplierFor]). Then:
  /// * Android: TextToSpeech rate = value × 2, so value = multiplier / 2.
  /// * Windows (WinRT SpeechSynthesizer): SpeakingRate = value + 0.5, so value = multiplier − 0.5.
  /// * macOS: AVSpeechUtterance rate, 0.5 ≈ normal.
  static double platformRateFor(double slider, TargetPlatform platform) {
    final multiplier = speedMultiplierFor(slider);
    switch (platform) {
      case TargetPlatform.android:
        return multiplier / 2;
      case TargetPlatform.windows:
        return multiplier - 0.5;
      case TargetPlatform.macOS:
        return (0.5 * multiplier).clamp(0.1, 0.9);
      default:
        return multiplier;
    }
  }

  double _platformRate(double slider) => platformRateFor(slider, defaultTargetPlatform);

  void _setSpeaking(bool value) {
    if (_isSpeaking == value || _disposed) return;
    _isSpeaking = value;
    notifyListeners();
  }

  void _setTabletSpeaker(bool value) {
    if (_onTabletSpeaker == value || _disposed) return;
    _onTabletSpeaker = value;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _queue.clear();
    final talking = _utteranceDone != null;
    _finishUtterance();
    if (talking) {
      try {
        _tts?.stop();
      } catch (_) {}
    }
    super.dispose();
  }

  // MARK: Voices

  static const _preferredLocales = [
    'en-us', 'en-gb', 'en-au', 'en-ie', 'en-ca', 'en-nz', 'en-za', 'en-in',
  ];

  static const _qualityRank = {
    'very high': 5,
    'premium': 5,
    'high': 4,
    'enhanced': 4,
    'normal': 3,
    'default': 3,
    'low': 2,
    'very low': 1,
  };

  /// English voices from flutter_tts `getVoices`, best first, arranged so consecutive
  /// indices sound distinct (alternating gender when known, otherwise accents).
  @visibleForTesting
  static List<Map<String, String>> rankEnglishVoices(dynamic raw) {
    if (raw is! List) return const [];
    final voices = <Map<String, String>>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final map = <String, String>{};
      item.forEach((k, v) {
        if (k != null && v != null) map[k.toString()] = v.toString();
      });
      final name = map['name'] ?? '';
      final locale = (map['locale'] ?? '').replaceAll('_', '-');
      if (name.isEmpty || !locale.toLowerCase().startsWith('en')) continue;
      final features = (map['features'] ?? '').toLowerCase();
      if (features.contains('notinstalled')) continue; // Android: voice data not downloaded
      if (map['network_required'] == '1') continue; // Android: avoid slow network voices
      final lowerName = name.toLowerCase();
      if (lowerName.contains('eloquence') || lowerName.contains('novelty')) continue;
      map['locale'] = map['locale'] ?? locale;
      voices.add(map);
    }

    int quality(Map<String, String> v) => _qualityRank[(v['quality'] ?? '').toLowerCase()] ?? 3;
    int localeRank(Map<String, String> v) {
      final l = (v['locale'] ?? '').toLowerCase().replaceAll('_', '-');
      final i = _preferredLocales.indexOf(l);
      return i < 0 ? _preferredLocales.length : i;
    }

    voices.sort((a, b) {
      final q = quality(b).compareTo(quality(a));
      if (q != 0) return q;
      final r = localeRank(a).compareTo(localeRank(b));
      if (r != 0) return r;
      return (a['name'] ?? '').compareTo(b['name'] ?? '');
    });

    // Drop duplicates (same name + locale).
    final seen = <String>{};
    final unique = voices.where((v) => seen.add('${v['name']}|${v['locale']}')).toList();

    String gender(Map<String, String> v) => (v['gender'] ?? '').toLowerCase();
    final female = unique.where((v) => gender(v) == 'female').toList();
    final male = unique.where((v) => gender(v) == 'male').toList();
    if (female.isNotEmpty && male.isNotEmpty) {
      // Windows reports gender: alternate it, starting with the best voice's.
      final other = unique.where((v) => gender(v) != 'female' && gender(v) != 'male').toList();
      final first = gender(unique.first) == 'male' ? male : female;
      final second = identical(first, male) ? female : male;
      final result = <Map<String, String>>[];
      for (var i = 0; i < first.length || i < second.length; i++) {
        if (i < first.length) result.add(first[i]);
        if (i < second.length) result.add(second[i]);
      }
      return result..addAll(other);
    }

    // No gender info (Android): round-robin across accents so neighbours differ.
    final byLocale = <String, List<Map<String, String>>>{};
    for (final v in unique) {
      byLocale.putIfAbsent((v['locale'] ?? '').toLowerCase(), () => []).add(v);
    }
    final groups = byLocale.values.toList();
    final result = <Map<String, String>>[];
    for (var i = 0; result.length < unique.length; i++) {
      for (final g in groups) {
        if (i < g.length) result.add(g[i]);
      }
    }
    return result;
  }
}

class _Line {
  _Line(this.text, this.voiceIndex, this.onDone, {this.khmer = false, this.onTabletSpeaker = false});
  final String text;
  final int voiceIndex;
  final VoidCallback? onDone;
  final bool khmer;
  final bool onTabletSpeaker;
}
