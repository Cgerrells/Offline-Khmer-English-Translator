import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter/widgets.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../ai/ondevice/early_work.dart';
import '../ai/ondevice/fix_helper.dart';
import '../ai/ondevice/language_lock.dart';
import '../ai/ondevice/sota_asr.dart' show wavToSamples;
import '../ai/translation_types.dart';
import '../ai/speaker_registry.dart';
import '../audio/audio_chunk.dart';
import '../audio/capture_service.dart';
import '../audio/output_route.dart';
import '../storage/conversation_store.dart';
import '../storage/correction_store.dart';
import '../storage/family_store.dart';
import '../storage/recording_store.dart';
import '../storage/settings.dart';
import '../tts/narrator.dart';
import '../tts/offline_speech_engine.dart' show SpeechPlayer;
import 'family_recognizer.dart';
import 'heat_guard.dart';

/// One translated line in the transcript.
class Utterance {
  Utterance({
    required this.id,
    required this.speakerId,
    required this.khmer,
    required this.english,
    required this.time,
    this.fromEnglish = false,
    this.recording,
    this.fixed = false,
  });

  final int id;
  String speakerId;
  final String khmer;
  final String english;
  final DateTime time;

  /// The WAV file name of the line's sound clip, when one was kept.
  final String? recording;

  /// True when the piece was English speech: [khmer] is the translation of
  /// [english], which is the transcription. Never narrated aloud.
  final bool fromEnglish;

  /// True when a person corrected this line, or a remembered fix was used for it.
  final bool fixed;
}

/// What [TranslatorController.undoFix] needs to take a correction back.
class FixUndo {
  const FixUndo._(this._old, this._change);

  final Utterance _old;
  final ({Correction added, Correction? replaced})? _change;
}

/// What the error banner offers to do about an error.
enum TranslatorErrorAction {
  /// Microphone permission denied: open / explain the OS settings.
  openSettingsApp,
}

/// Translates one clip. Injectable for tests.
abstract class TranslationService {
  Future<List<TranslatedSegment>> translate({
    required Uint8List chunkWav,
    required double chunkDuration,
    required List<SpeakerReference> references,
    required List<String> recentContext,
  });

  Future<IdentifyResult> identify({
    required Uint8List unknownWav,
    required List<SpeakerReference> candidates,
  });
}

typedef TranslationServiceFactory = TranslationService Function();
typedef WakelockSetter = Future<void> Function(bool enabled);

/// Owns capture, speaker registry, narrator and the
/// serial translation queue, and exposes everything the UI shows.
class TranslatorController extends ChangeNotifier {
  /// Shown in the transcript when the service returned Khmer but no English translation.
  static const untranslatedCardText = '(Could not translate)';

  /// Shown in the transcript when the service could not understand the audio at all.
  static const notUnderstoodCardText = '(Unclear)';

  TranslatorController({
    required this.settings,
    required this._translationFactory,
    CaptureService? capture,
    OutputRouteService? routes,
    SpeakerRegistry? speakers,
    FamilyStore? family,
    Narrator? narrator,
    WakelockSetter? setWakelock,
    TargetPlatform? platform,
    DateTime Function()? clock,
    this.conversation,
    SavedConversation? saved,
    this.recordings,
    this.corrections,
    this.clipPlayer,
    this.heat,
  })  : capture = capture ?? CaptureService(),
        routes = routes ?? OutputRouteService(),
        speakers = speakers ?? SpeakerRegistry(),
        family = family ?? FamilyStore.inMemory(),
        narrator = narrator ?? Narrator(),
        _setWakelock = setWakelock ?? ((on) => WakelockPlus.toggle(enable: on)),
        platform = platform ?? defaultTargetPlatform {
    _lastFaceToFace = settings.faceToFace;
    recognizer = FamilyRecognizer(family: this.family, speakers: this.speakers, clock: clock ?? DateTime.now)
      ..onSilentMerge = merge
      ..onSpeak = _sayAloud
      ..onAsk = _askAloud;
    _seedMe();
    _restoreSaved(saved);
  }

  final AppSettings settings;
  final CaptureService capture;
  final OutputRouteService routes;
  final SpeakerRegistry speakers;

  /// Saved relatives (names + voice samples), kept on this device.
  final FamilyStore family;

  /// Where the conversation is saved between opens; null saves nothing.
  final ConversationStore? conversation;

  /// Where the sound clips of shown lines are kept; null keeps none.
  final RecordingStore? recordings;

  /// The sentences people corrected; null remembers none.
  final CorrectionStore? corrections;

  /// Plays a line's kept sound; null when the device can't.
  final SpeechPlayer? clipPlayer;

  /// Tells when the device is too hot for the slower translator; null where nobody asks.
  final HeatGuard? heat;

  /// Decides when to ask "is this ...?" for each new voice.
  late final FamilyRecognizer recognizer;
  final Narrator narrator;
  final TargetPlatform platform;

  final TranslationServiceFactory _translationFactory;
  final WakelockSetter _setWakelock;

  // MARK: Observable state

  final List<Utterance> _utterances = [];
  List<Utterance> get utterances => List.unmodifiable(_utterances);

  bool _isListening = false;
  bool get isListening => _isListening;

  /// Meter level 0..1. Changes often: the listen button listens to [levelListenable].
  final ValueNotifier<double> levelListenable = ValueNotifier(0);
  double get level => levelListenable.value;

  bool _isHearingSpeech = false;
  bool get isHearingSpeech => _isHearingSpeech;

  OutputRoute _route = OutputRoute.computer;
  OutputRoute get route => _route;

  int _pendingCount = 0;
  int get pendingCount => _pendingCount;

  String _statusText = '';
  String get statusText => _statusText;

  String? _errorMessage;
  String? get errorMessage => _errorMessage;

  TranslatorErrorAction? _errorAction;
  TranslatorErrorAction? get errorAction => _errorAction;

  /// False until the controller has finished initialising.
  bool _isLoaded = false;
  bool get isLoaded => _isLoaded;

  bool _isStarting = false;
  bool get isStarting => _isStarting;

  // MARK: Private state

  final List<AudioChunk> _queue = [];
  bool _isProcessing = false;
  bool _workerRunning = false;

  /// Bumped by [clearConversation] so in-flight results from the old conversation are dropped.
  int _generation = 0;
  String? _lastSpokenSpeakerId;
  bool _errorIsTransient = false;
  Timer? _unpauseTimer;
  int _nextUtteranceId = 1;
  bool _initialized = false;
  bool _disposed = false;

  /// The waiting one-second save, if any.
  Timer? _saveTimer;
  AppLifecycleListener? _lifecycle;

  TranslationService? _cachedClient;

  final List<StreamSubscription<dynamic>> _subs = [];

  bool get isDesktop =>
      platform == TargetPlatform.windows ||
      platform == TargetPlatform.macOS ||
      platform == TargetPlatform.linux;

  // MARK: Init

  /// Hooks up services. Call once after construction.
  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    _updateStatus();

    capture.sensitivity = settings.sensitivity;
    _lastSensitivity = settings.sensitivity;
    _lastSpeakAloud = settings.speakAloud;
    _lastSpeakOnSpeaker = _speakerAllowed;
    _lastKhmerWithHeadphones = settings.khmerWithHeadphones;
    _subs.add(capture.chunks.listen(_enqueue));
    _subs.add(capture.earlyChunks.listen(_prepareEarly));
    _subs.add(capture.earlyCancelled.listen((_) => _cancelEarly()));
    _subs.add(capture.levels.listen(_levelChanged));
    _subs.add(capture.speechActivity.listen(_speechActivityChanged));
    _subs.add(capture.errors.listen(_captureFailed));
    _subs.add(routes.changes.listen(_routeChanged));

    speakers.addListener(_forwardChange);
    family.addListener(_forwardChange);
    corrections?.addListener(_forwardChange);
    recognizer.addListener(_recognizerChanged);
    narrator.addListener(_narratorChanged);
    settings.addListener(_settingsChanged);
    // The family store may have finished loading after construction.
    if (speakers.meSpeakerId == null) _seedMe();

    if (conversation != null) {
      _lifecycle = AppLifecycleListener(onPause: _onBackground, onHide: _onBackground);
    }

    // With both stores, clips of lines that are gone go away.
    if (conversation != null && recordings != null) unawaited(saveNow());

    unawaited(narrator.init().catchError((Object e) {
      debugPrint('Narrator init failed: $e');
    }).then((_) => _notify())); // lines from last time get their play buttons

    try {
      _route = await routes.current();
    } catch (_) {}

    if (_disposed) return;
    _isLoaded = true;
    _updateStatus();
    notifyListeners();
  }

  void _forwardChange() => _notify();

  void _recognizerChanged() {
    _scheduleAskAloud();
    _notify();
  }

  bool _lastNarratorSpeaking = false;
  bool _lastNarratorOnTabletSpeaker = false;
  void _narratorChanged() {
    final speaking = narrator.isSpeaking;
    final onTablet = narrator.isSpeakingOnTabletSpeaker;
    if (speaking == _lastNarratorSpeaking && onTablet == _lastNarratorOnTabletSpeaker) return;
    _lastNarratorSpeaking = speaking;
    _lastNarratorOnTabletSpeaker = onTablet;
    if (!speaking) _playingUtteranceId = null; // stopped, or its voice failed
    _updateCapturePause(speaking);
  }

  double _lastSensitivity = -1;
  bool _lastSpeakAloud = true;
  late bool _lastFaceToFace;
  bool _lastSpeakOnSpeaker = false;
  bool _lastKhmerWithHeadphones = true;
  void _settingsChanged() {
    if (settings.sensitivity != _lastSensitivity) {
      _lastSensitivity = settings.sensitivity;
      capture.sensitivity = settings.sensitivity;
    }
    if (_lastFaceToFace != settings.faceToFace) {
      _lastFaceToFace = settings.faceToFace;
      _faceToFaceChanged();
    }
    if (_lastSpeakAloud && !settings.speakAloud) narrator.stop();
    if (_lastSpeakOnSpeaker && !_speakerAllowed) narrator.stop();
    // Khmer with headphones turned off: stop the Khmer line on the tablet speaker,
    // but leave English playing in the headphones alone.
    if (_lastKhmerWithHeadphones && !settings.khmerWithHeadphones &&
        _route.isHeadphones &&
        narrator.isSpeakingOnTabletSpeaker &&
        _playingUtteranceId == null) {
      narrator.stop();
    }
    _lastKhmerWithHeadphones = settings.khmerWithHeadphones;
    _lastSpeakOnSpeaker = _speakerAllowed;
    _lastSpeakAloud = settings.speakAloud;
    _updateStatus();
    _notify();
  }

  // MARK: Listening

  void toggleListening() {
    if (_isListening) {
      stop();
    } else {
      start();
    }
  }

  Future<void> start() async {
    if (_isListening || _isStarting || _teaching || _fixing) return;

    _isStarting = true;
    _updateStatus();
    _notify();

    final granted = await capture.hasPermission();
    if (!granted) {
      _isStarting = false;
      _updateStatus();
      _showError(micPermissionMessage, TranslatorErrorAction.openSettingsApp, transient: false);
      return;
    }

    if (_fixing) {
      _isStarting = false; // the Fix screen opened meanwhile: it goes first
      _updateStatus();
      _notify();
      return;
    }
    capture.sensitivity = settings.sensitivity;
    _buzz();
    try {
      await capture.start();
    } catch (e) {
      _isStarting = false;
      _updateStatus();
      if (_looksLikePermissionError(e)) {
        _showError(micPermissionMessage, TranslatorErrorAction.openSettingsApp, transient: false);
      } else {
        _showError("Couldn't start the microphone: ${_describePlain(e)}", null, transient: false);
      }
      return;
    }

    _isStarting = false;
    _isListening = true;
    try {
      _route = await routes.current();
    } catch (_) {}
    _lastSpokenSpeakerId = null;
    _wakelock(true);
    if (_errorAction == TranslatorErrorAction.openSettingsApp) _clearError();
    _updateCapturePause(narrator.isSpeaking);
    _scheduleAskAloud();
    _notify();
  }

  Future<void> stop() async {
    if (!_isListening) return;
    _isListening = false;
    _quietTimer?.cancel();
    _buzz();
    levelListenable.value = 0;
    _isHearingSpeech = false;
    _unpauseTimer?.cancel();
    _unpauseTimer = null;
    capture.paused = false;
    _wakelock(false);
    _updateStatus();
    _notify();
    // Flushes any in-progress utterance; it arrives through `chunks` shortly after.
    try {
      await capture.stop();
    } catch (e) {
      debugPrint('capture.stop failed: $e');
    }
  }

  /// A short vibration: listening starts or stops.
  void _buzz() {
    if (platform != TargetPlatform.android) return;
    HapticFeedback.mediumImpact().catchError((Object _) {});
  }

  void _wakelock(bool on) {
    _setWakelock(on).catchError((Object e) {
      debugPrint('Wakelock failed: $e');
    });
  }

  /// Text for a denied microphone permission, per platform.
  String get micPermissionMessage {
    switch (platform) {
      case TargetPlatform.android:
        return 'Microphone access is turned off. Tap “Open Settings”, then Permissions › Microphone › Allow '
            '(or go to Settings › Apps › Khmer Translator › Permissions), then try again.';
      case TargetPlatform.windows:
        return 'Microphone access is turned off. Open Windows Settings › Privacy & security › Microphone, '
            'turn on “Microphone access” and “Let desktop apps access your microphone”, then try again.';
      case TargetPlatform.macOS:
        return 'Microphone access is turned off. Open System Settings › Privacy & Security › Microphone '
            'and allow Khmer Translator.';
      default:
        return 'Couldn\'t use the microphone. Check that one is connected and that this app may use it.';
    }
  }

  static bool _looksLikePermissionError(Object e) {
    final text = e.toString().toLowerCase();
    return text.contains('permission') || text.contains('denied') || text.contains('access');
  }

  // MARK: Capture callbacks

  void _levelChanged(double value) {
    if (!_isListening) return;
    final clamped = value.isFinite ? value.clamp(0.0, 1.0) : 0.0;
    final current = levelListenable.value;
    if ((clamped - current).abs() > 0.01 || (clamped == 0 && current != 0)) {
      levelListenable.value = clamped;
    }
  }

  void _speechActivityChanged(bool active) {
    if (_teaching || _fixMicUsed || _isHearingSpeech == active) return;
    _isHearingSpeech = active;
    _restartQuietTimer();
    _updateStatus();
    _notify();
  }

  void _captureFailed(Object error) {
    stopSayingAgain(); // the Fix screen's mic stopped
    if (!_isListening) return;
    // The platform ended capture on its own (device unplugged, another app took the mic…).
    if (!capture.isRunning) {
      _isListening = false;
      levelListenable.value = 0;
      _isHearingSpeech = false;
      _unpauseTimer?.cancel();
      capture.paused = false;
      _wakelock(false);
      _updateStatus();
      _showError('The microphone stopped (${_describePlain(error)}). ${tapVerbFor(platform)} the button to start again.',
          null, transient: false);
    }
  }

  void _routeChanged(OutputRoute newRoute) {
    if (newRoute == _route) return;
    final hadHeadphones = _route.isHeadphones;
    _route = newRoute;
    if (hadHeadphones && !newRoute.isHeadphones && !_speakerAllowed) {
      // Headphones were removed and the speaker is not allowed: don't keep talking out loud.
      // A line the user started with the play button keeps playing.
      if (_playingUtteranceId == null) narrator.stop();
    }
    _updateCapturePause(narrator.isSpeaking);
    _notify();
  }

  /// While the narrator talks without confirmed headphones (or out loud through the
  /// built-in speaker), discard mic input so we don't translate our own voice. Resume
  /// shortly after it finishes (lets the echo die down).
  void _updateCapturePause(bool narratorSpeaking) {
    _unpauseTimer?.cancel();
    _unpauseTimer = null;

    final shouldPause = _isListening &&
        narratorSpeaking &&
        (!_route.isHeadphones || narrator.isSpeakingOnTabletSpeaker);
    if (shouldPause) {
      capture.paused = true;
    } else if (capture.paused) {
      _unpauseTimer = Timer(const Duration(milliseconds: 350), () {
        _unpauseTimer = null;
        if (_disposed) return;
        capture.paused = _isListening &&
            narrator.isSpeaking &&
            (!_route.isHeadphones || narrator.isSpeakingOnTabletSpeaker);
        _updateStatus();
        _notify();
      });
    }
    _updateStatus();
    _notify();
  }

  /// True when the app currently talks through the speaker without headphones.
  bool get isMicPausedForSpeech => _isListening && capture.paused;

  // MARK: Serial translation queue

  void _enqueue(AudioChunk chunk) {
    if (_disposed) return;
    if (_teaching) {
      _taught.add(chunk); // "Teach my voice": a sample of the user, not conversation
      return;
    }
    if (_fixMicUsed) {
      // "Say it again" on the Fix screen: only the first clip counts, and none of
      // them is conversation, also when it arrives late.
      if (_sayingAgain && _onceChunk == null) {
        _onceChunk = chunk;
        stopSayingAgain();
      }
      return;
    }
    _languageOf[chunk] = _talking;
    _queue.add(chunk);
    _recomputePending();
    _startWorkerIfNeeded();
  }

  /// The person paused: start on their sentence now. When they really were
  /// done, the same clip arrives in [_enqueue] and its work is already under way.
  void _prepareEarly(AudioChunk chunk) {
    if (_disposed || _teaching || _fixing) return;
    final client = _client();
    if (client is LanguageLock) (client as LanguageLock).onlyLanguage = _talking;
    if (client is EarlyTranslator) (client as EarlyTranslator).prepare(chunk.toWav());
  }

  /// They kept talking: that work was for half a sentence.
  void _cancelEarly() {
    if (_disposed) return;
    final client = _client();
    if (client is EarlyTranslator) (client as EarlyTranslator).cancelPrepared();
  }

  /// The English words so far of the sentence being translated, if the
  /// translator can tell.
  ValueListenable<String>? get partialEnglish {
    final client = _client();
    return client is EarlyTranslator ? (client as EarlyTranslator).partialEnglish : null;
  }

  void _startWorkerIfNeeded() {
    if (_workerRunning || _queue.isEmpty) return;
    _workerRunning = true;
    unawaited(_drain(_generation));
  }

  Future<void> _drain(int gen) async {
    while (gen == _generation && _queue.isNotEmpty && !_disposed) {
      final chunk = _queue.removeAt(0);
      _isProcessing = true;
      _recomputePending();
      await _process(chunk, gen);
      if (gen == _generation) {
        _isProcessing = false;
        _recomputePending();
      }
    }
    if (gen == _generation) {
      _workerRunning = false;
      _isProcessing = false;
      _recomputePending();
      // Nothing recorded in an expired answer window can still arrive.
      if (!_isHearingSpeech) recognizer.dropExpiredAnswerWindow();
      // Queue idle: now is the time to ask which relative a new voice is.
      if (!_disposed) unawaited(recognizer.pump(_client()));
    }
  }

  void _recomputePending() {
    final count = _queue.length + (_isProcessing ? 1 : 0);
    if (_pendingCount != count) _pendingCount = count;
    _updateStatus();
    _notify();
  }

  Future<void> _process(AudioChunk chunk, int gen) async {
    final client = _client();
    // Each reference is up to 6 s of WAV sent inline with every clip; a few (most
    // recently heard first) keeps requests small while covering most conversations.
    final references = speakers.references(SpeakerRegistry.referenceCap);
    final start = _utterances.length > 6 ? _utterances.length - 6 : 0;
    final context = _utterances.sublist(start).map((u) => u.english).toList();

    unawaited(heat?.check());
    if (client is LanguageLock) (client as LanguageLock).onlyLanguage = _languageOf[chunk];
    try {
      final segments = await client.translate(
        chunkWav: chunk.toWav(),
        chunkDuration: chunk.duration,
        references: references,
        recentContext: context,
      );
      if (gen != _generation || _disposed) return;
      if (_appendTranslations(segments, chunk)) _onResolved();
      if (_errorMessage != null && _errorIsTransient) _clearError();
    } catch (e) {
      if (gen != _generation || _disposed) return;
      _report(e);
    }
  }

  /// Returns whether the registry resolved speakers (false when there was nothing to show).
  bool _appendTranslations(List<TranslatedSegment> segments, AudioChunk chunk) {
    // Keep everything the service returned for a piece of audio; drop only segments with
    // nothing at all (no speaker label, no Khmer, no English).
    final useful = segments
        .where((s) =>
            s.speaker.trim().isNotEmpty ||
            s.khmer.trim().isNotEmpty ||
            s.english.trim().isNotEmpty)
        .toList();
    if (useful.isEmpty) return false;

    // The speaker a pending question is about, as they were before this chunk. If the
    // on-device service labels the answer (said by the user) as them, this chunk must not become their voice.
    final asked = recognizer.pendingAnswerSpeakerId;
    final askedBefore = asked == null ? null : speakers.speaker(asked);
    final askedId = askedBefore?.id;
    final askedReference = askedBefore?.referenceSamples;
    final askedHeard = askedBefore?.lastHeard;
    var askedAnswered = false;

    final ids = speakers.resolve(useful, chunk);
    final created = speakers.createdInLastResolve;
    final shown = <String>{};
    final answered = <String>{};
    // With "keep the sound" on, the clip is kept when it puts at least one new line.
    final keep = settings.keepSound && recordings != null;
    final recordingName = keep ? RecordingStore.nameFor(chunk.startedAt) : null;
    var added = 0;
    for (var i = 0; i < useful.length && i < ids.length; i++) {
      final segment = useful[i];
      final speakerId = ids[i];
      // A corrected sentence keeps its correction, also when the clip was translated
      // before the correction was made.
      final said = segment.fromEnglish ? segment.english : segment.khmer;
      final fix = corrections?.meaningOf(said, fromEnglish: segment.fromEnglish);
      final english = (fix != null && !segment.fromEnglish ? fix : segment.english).trim();
      final khmer = (fix != null && segment.fromEnglish ? fix : segment.khmer).trim();
      final offset = (segment.start ?? 0) < 0 ? 0.0 : (segment.start ?? 0);
      final time = chunk.startedAt.add(Duration(milliseconds: (offset * 1000).round()));
      // The service understood the voice but not the words (or neither): show a card, don't
      // treat it as an answer or read it aloud.
      final failed = english.isEmpty;
      final displayEnglish = failed
          ? (khmer.isNotEmpty ? untranslatedCardText : notUnderstoodCardText)
          : english;
      // While the answer is weighed (it may save their voice), they keep their old sample.
      final asAsked = !askedAnswered && askedId != null ? speakers.speaker(speakerId) : null;
      final swapped = asAsked != null && asAsked.id == askedId ? asAsked : null;
      final resolvedReference = swapped?.referenceSamples;
      if (swapped != null) swapped.referenceSamples = askedReference!;
      // A spoken answer to the app's question: not part of the conversation.
      if (!failed && recognizer.consumeAnswer(speakerId, english, spokenAt: time)) {
        answered.add(speakerId);
        if (swapped != null) {
          askedAnswered = true;
          speakers.restore(askedId!); // no write-back of this chunk as their voice
        }
        continue;
      }
      if (swapped != null) swapped.referenceSamples = resolvedReference!;
      shown.add(speakerId);
      // Nothing understood at all: keep the single "not understood" card, don't
      // add another one when the last line already says it.
      if (khmer.isEmpty &&
          english.isEmpty &&
          _utterances.isNotEmpty &&
          _utterances.last.english.trim() == notUnderstoodCardText) {
        continue;
      }
      _utterances.add(Utterance(
        id: _nextUtteranceId++,
        speakerId: speakerId,
        khmer: khmer,
        english: displayEnglish,
        time: time,
        fromEnglish: segment.fromEnglish,
        recording: recordingName,
        fixed: fix != null,
      ));
      added++;
      if (fix != null) corrections!.countUse(said, fromEnglish: segment.fromEnglish);
      // English speech is already English: no need to hear it read back. Its Khmer
      // translation is read aloud instead (never with the speaker's name).
      if (!failed) {
        if (segment.fromEnglish) {
          if (khmer.isNotEmpty) _narrateKhmer(khmer);
        } else {
          _narrate(english, speakerId);
        }
      }
    }
    // They didn't really speak: keep their place in the "most recently heard" order.
    if (askedAnswered && !shown.contains(askedId)) speakers.restore(askedId!, lastHeard: askedHeard);
    if (added > 0 && keep) {
      unawaited(recordings!.add(recordingName!, chunk.toWav()));
    }
    // A voice first heard answering (e.g. the user, with no Me voice) isn't asked about.
    _dismissAfterResolve = {
      for (final id in answered)
        if (created.contains(id) && !shown.contains(id)) id,
    };
    _updateStatus();
    _notify();
    return true;
  }

  /// New speakers whose only lines were spoken answers; dismissed once the recognizer knows them.
  Set<String> _dismissAfterResolve = const {};

  void _onResolved() {
    recognizer.onResolved();
    for (final id in _dismissAfterResolve) {
      recognizer.dismiss(id);
    }
    _dismissAfterResolve = const {};
  }

  TranslationService _client() {
    final existing = _cachedClient;
    if (existing != null) return existing;
    final client = _translationFactory();
    _cachedClient = client;
    return client;
  }

  // MARK: Narration

  /// Speak when voice is on and: headphones are in, the route is unknown (Windows /
  /// desktop: mic is paused while talking), or the user allows the built-in speaker.
  bool get _mayNarrate => _englishRoute() != null;

  /// Whether the screen in use may talk through the built-in speaker: each has its switch.
  bool get _speakerAllowed =>
      settings.faceToFace ? settings.speakFaceToFace : settings.speakOnSpeaker;

  /// Where an English line goes right now: null = stay silent, true = built-in speaker,
  /// false = earbuds / system output.
  bool? _englishRoute() {
    if (_route.isHeadphones && settings.speakAloud) return false;
    if (_speakerAllowed) return true;
    if (_route.kind == RouteKind.unknown && settings.speakAloud) return false;
    return null;
  }

  /// Where a Khmer translation of English speech goes right now: null = stay silent,
  /// true = built-in speaker (Khmer only goes through the engine, on the speaker).
  /// With headphones connected, [AppSettings.khmerWithHeadphones] decides; without
  /// headphones, the switch of the screen in use does.
  bool? _khmerRoute() {
    final allowed = _route.isHeadphones ? settings.khmerWithHeadphones : _speakerAllowed;
    if (allowed && narrator.canSpeak(khmer: true)) return true;
    return null;
  }

  void _narrate(String text, String speakerId) {
    if (_fixing) return; // the mic may be open for the Fix screen
    final route = _englishRoute();
    if (route == null) return;
    // The user said it themselves: no need to hear it again.
    final me = speakers.meSpeakerId;
    if (me != null && speakers.speaker(speakerId)?.id == me) {
      _lastSpokenSpeakerId = me; // whoever speaks next is announced again
      return;
    }
    narrator.rate = settings.speechRate;
    final speaker = speakers.speaker(speakerId);
    var line = text;
    if (settings.announceSpeaker && speakerId != _lastSpokenSpeakerId && speaker != null) {
      line = '${_spokenName(speaker)}: $text';
    }
    _lastSpokenSpeakerId = speakerId;
    narrator.speak(line, speaker?.voiceIndex ?? 0, onTabletSpeaker: route);
  }

  /// Reads a Khmer translation of English speech aloud (no name prefix, even when the
  /// user's own voice said it).
  void _narrateKhmer(String text) {
    if (_fixing) return;
    final route = _khmerRoute();
    if (route == null) return;
    narrator.rate = settings.speechRate;
    narrator.speak(text, 0, khmer: true, onTabletSpeaker: route);
  }

  void stopSpeaking() {
    _playingUtteranceId = null;
    narrator.stop();
    _notify();
  }

  // MARK: Play button

  int? _playingUtteranceId;

  /// The utterance currently being read aloud by [togglePlay], or null.
  int? get playingUtteranceId => _playingUtteranceId;

  /// Whether [u] can be read aloud with the play button: it has a translation (not the
  /// untranslated placeholder) and the narrator can speak that language.
  bool canPlay(Utterance u) {
    if (u.fromEnglish) {
      return u.khmer.trim().isNotEmpty &&
          u.khmer.trim() != untranslatedCardText &&
          narrator.canSpeak(khmer: true);
    }
    return u.english.trim().isNotEmpty &&
        u.english.trim() != notUnderstoodCardText &&
        narrator.canSpeak(khmer: false);
  }

  /// Reads [u]'s translation aloud on the built-in speaker whatever the settings say,
  /// or stops it when [u] is already playing.
  void togglePlay(Utterance u) {
    if (_playingUtteranceId == u.id) {
      narrator.stop();
      _playingUtteranceId = null;
      _notify();
      return;
    }
    if (!canPlay(u)) return;
    narrator.stop();
    narrator.rate = settings.speechRate;
    final id = u.id;
    final khmer = u.fromEnglish;
    final text = khmer ? u.khmer.trim() : u.english.trim();
    _playingUtteranceId = id;
    narrator.speak(
      text,
      0,
      khmer: khmer,
      onTabletSpeaker: true,
      onDone: () {
        // A finished older line must not clear a newer one's id.
        if (_playingUtteranceId == id) {
          _playingUtteranceId = null;
          _notify();
        }
      },
    );
    _notify();
  }

  /// App speech (spoken-answer confirmations), queued after narration like any line.
  void _sayAloud(String text) {
    final route = _englishRoute();
    if (route == null) return;
    narrator.rate = settings.speechRate;
    narrator.speak(text, 0, onTabletSpeaker: route);
    _lastSpokenSpeakerId = null; // the next translation announces its speaker again
  }

  /// Asks [question] aloud for a prompt, queued after any narration; [onDone] opens the answer window.
  void _askAloud(String question, VoidCallback onDone) {
    final route = _englishRoute();
    if (route == null) return;
    narrator.rate = settings.speechRate;
    narrator.speak(question, 0, onDone: onDone, onTabletSpeaker: route);
    _lastSpokenSpeakerId = null;
  }

  bool _askScheduled = false;

  /// Checks for a prompt to ask aloud once the current change has settled (so a spoken
  /// confirmation like "Okay, Mom" is queued before the next question).
  void _scheduleAskAloud() {
    if (_askScheduled || _disposed) return;
    _askScheduled = true;
    scheduleMicrotask(() {
      _askScheduled = false;
      if (!_disposed) _maybeAskAloud();
    });
  }

  /// Hands-free: asks the active prompt aloud once, when the app may speak and knows the
  /// user's voice. Without a Me voice, the first such chance shows a one-time tip instead.
  void _maybeAskAloud() {
    final id = recognizer.activePrompt;
    if (id == null || !_isListening || settings.faceToFace || !_mayNarrate || recognizer.hasAskedAloud(id)) return;
    if (family.me == null) {
      if (!settings.meVoiceTipShown) {
        settings.meVoiceTipShown = true;
        _showMeVoiceTip = true;
        _notify();
      }
      return;
    }
    final String question;
    switch (recognizer.stateOf(id)) {
      case RecognitionState.guess:
        final name = family.person(recognizer.guessOf(id) ?? '')?.name;
        if (name == null) return;
        question = 'Is this $name?';
      case RecognitionState.whoIsThis:
        question = 'Who is this?';
      default:
        return;
    }
    final state = recognizer.stateOf(id);
    recognizer.markAskedAloud(id);
    // The 10 s answer window starts when the question has been spoken, not when it is queued.
    _askAloud(question, () {
      if (!_disposed && recognizer.stateOf(id) == state) recognizer.askedAloud(id);
    });
  }

  bool _showMeVoiceTip = false;

  /// Show "Teach the app your voice to answer out loud" (once per install).
  bool get showMeVoiceTip => _showMeVoiceTip;

  void dismissMeVoiceTip() {
    if (!_showMeVoiceTip) return;
    _showMeVoiceTip = false;
    _notify();
  }

  // MARK: Spoken answers

  /// The prompt for [speakerId] was asked aloud: the user's own voice may answer for 10 s.
  void askedAloud(String speakerId) => recognizer.askedAloud(speakerId);

  /// 🎤 tapped: the next utterance (any voice, 8 s) answers [speakerId]'s prompt, or with
  /// [forNameField] fills the name field. Starts listening if needed.
  void listenForAnswer(String speakerId, {String? forNameField}) {
    recognizer.listenForAnswer(speakerId, forNameField: forNameField);
    if (!_isListening) unawaited(start());
  }

  /// Stops waiting for a spoken answer (see [FamilyRecognizer.cancelAnswerWindow]).
  void cancelAnswerWindow({String? speakerId, bool nameFieldOnly = false}) =>
      recognizer.cancelAnswerWindow(speakerId: speakerId, nameFieldOnly: nameFieldOnly);

  /// Saves the user's own voice ("Teach my voice") and uses it in this conversation.
  Future<void> setMeVoice(Int16List sample) async {
    await family.setMe(sample);
    _showMeVoiceTip = false;
    _seedMe();
    _notify();
  }

  static const teachDuration = Duration(seconds: 5);

  bool _teaching = false;
  List<AudioChunk> _taught = [];

  /// True while "Teach my voice" is recording.
  bool get isTeaching => _teaching;

  /// "Teach my voice": records about 5 s while not listening and saves the longest
  /// utterance as the user's own voice. False if it couldn't record enough speech.
  Future<bool> teachMyVoice() async {
    if (_teaching || _isListening || _isStarting || _fixing) return false;
    if (!await capture.hasPermission()) {
      _showError(micPermissionMessage, TranslatorErrorAction.openSettingsApp, transient: false);
      return false;
    }
    _teaching = true;
    _taught = [];
    _notify();
    try {
      capture.sensitivity = settings.sensitivity;
      await capture.start();
      await Future<void>.delayed(teachDuration);
      try {
        await capture.stop();
      } catch (e) {
        debugPrint('capture.stop failed: $e');
      }
      // The utterance still in progress is flushed onto `chunks` asynchronously.
      await Future<void>.delayed(Duration.zero);
    } catch (e) {
      debugPrint('Teach my voice failed: $e');
      _teaching = false;
      _notify();
      return false;
    } finally {
      _teaching = false;
    }
    if (_disposed) return false;
    final chunks = _taught;
    _taught = [];
    AudioChunk? longest;
    for (final c in chunks) {
      if (longest == null || c.samples.length > longest.samples.length) longest = c;
    }
    if (longest == null || longest.samples.length < FamilyRecognizer.minRememberSamples) {
      _notify();
      return false;
    }
    await setMeVoice(Int16List.fromList(longest.samples));
    return true;
  }

  /// Forgets the user's own voice. The live "Me" speaker stays until the conversation is cleared.
  Future<void> removeMeVoice() async {
    await family.removeMe();
    _notify();
  }

  void _seedMe() {
    final me = family.me;
    if (me == null) return;
    speakers.seedMe(me);
    recognizer.markLinked(speakers.meSpeakerId!);
  }

  /// Puts [saved] back: speakers (linked to their saved person when still known)
  /// and lines. Restored speakers are not asked about again.
  void _restoreSaved(SavedConversation? saved) {
    if (saved == null || saved.isEmpty) return;
    final restore = <Speaker>[];
    for (final s in saved.speakers) {
      if (s.id == SpeakerRegistry.meSpeakerLabel) continue; // Me comes from _seedMe
      final person = s.personId == null ? null : family.person(s.personId!);
      restore.add(Speaker(
        id: s.id,
        name: person?.name ?? s.name,
        colorIndex: s.colorIndex,
        voiceIndex: person?.voiceIndex ?? s.voiceIndex,
        referenceSamples: person?.sample ?? Int16List(0),
        lastHeard: s.lastHeard,
        personId: person?.id,
      ));
    }
    // A line of Me when Me no longer exists: a plain "Me" speaker.
    if (speakers.meSpeakerId == null &&
        saved.lines.any((l) => l.speakerId == SpeakerRegistry.meSpeakerLabel)) {
      restore.add(Speaker(
        id: SpeakerRegistry.meSpeakerLabel,
        name: 'Me',
        colorIndex: SpeakerRegistry.paletteSize - 1,
        voiceIndex: 0,
        referenceSamples: Int16List(0),
        lastHeard: saved.lines.first.time,
      ));
    }
    speakers.restoreSpeakers(restore, nextNumber: saved.nextSpeakerNumber);
    for (final s in restore) {
      if (s.personId != null) recognizer.markLinked(s.id);
    }
    for (final l in saved.lines) {
      _utterances.add(Utterance(
        id: _nextUtteranceId++,
        speakerId: l.speakerId,
        khmer: l.khmer,
        english: l.english,
        time: l.time,
        fromEnglish: l.fromEnglish,
        recording: l.recording,
        fixed: l.fixed,
      ));
    }
  }

  /// Whether translations will currently be read aloud (for the route subtitle).
  bool get willSpeak => _mayNarrate;

  // MARK: Speakers

  Speaker? speaker(String id) => speakers.speaker(id);

  List<Speaker> get allSpeakers => speakers.speakers;

  /// A speaker's name for narration: while we are still asking who they are, it is "Speaker n".
  String _spokenName(Speaker speaker) {
    switch (recognizer.stateOf(speaker.id)) {
      case RecognitionState.guess:
      case RecognitionState.whoIsThis:
      case RecognitionState.identifying:
        final number = speaker.id.startsWith('S') ? speaker.id.substring(1) : speaker.id;
        return 'Speaker $number';
      case RecognitionState.unasked:
      case RecognitionState.dismissed:
      case RecognitionState.confirmed:
        return speaker.name;
    }
  }

  void rename(String id, String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    final personId = speakers.speaker(id)?.personId;
    speakers.rename(id, trimmed);
    if (personId != null) _saveQuietly(family.rename(personId, trimmed));
    _notify();
  }

  /// Renames a speaker; a linked speaker renames the saved person too, and
  /// [remember] saves an unlinked speaker's voice as a new relative.
  Future<void> renameSpeaker(String id, String name, {required bool remember}) async {
    final trimmed = name.trim();
    final s = speakers.speaker(id);
    if (trimmed.isEmpty || s == null) return;
    final personId = s.personId;
    final liveId = s.id;
    speakers.rename(liveId, trimmed);
    if (personId != null) {
      await family.rename(personId, trimmed);
    } else {
      if (remember) await recognizer.rememberAs(liveId, trimmed);
      // Named by hand but not saved (switch off, or too little audio): the user has said who
      // this is, so stop asking, and drop any identify answer still on its way.
      final now = speakers.speaker(liveId);
      if (now != null && now.personId == null) recognizer.dismiss(now.id);
    }
    _notify();
  }

  /// Renames a saved person (Settings); a live speaker linked to them takes the new name.
  Future<void> renamePerson(String personId, String name) async {
    final speakerId = speakers.speakerForPerson(personId);
    if (speakerId != null) speakers.rename(speakerId, name);
    await family.rename(personId, name);
    _notify();
  }

  /// Deletes a saved person (Settings). A live speaker linked to them goes back to
  /// an ordinary unnamed speaker and is not asked about again.
  Future<void> deletePerson(String personId) async {
    _unlinkLive(personId);
    recognizer.forgetPerson(personId);
    await family.delete(personId);
    _notify();
  }

  /// Forgets every saved person (Settings), unlinking any live speakers.
  Future<void> forgetAllPeople() async {
    for (final p in family.people) {
      _unlinkLive(p.id);
      recognizer.forgetPerson(p.id);
    }
    await family.forgetAll();
    _notify();
  }

  void _unlinkLive(String personId) {
    final speakerId = speakers.speakerForPerson(personId);
    if (speakerId == null) return;
    speakers.unlink(speakerId);
    recognizer.dismiss(speakerId);
  }

  void confirmSpeaker(String id) => _linkAndNarrate(id, () => recognizer.confirm(id));

  void pickPerson(String speakerId, String personId) =>
      _linkAndNarrate(speakerId, () => recognizer.pick(speakerId, personId));

  void rejectSpeaker(String id) {
    recognizer.reject(id);
    _notify();
  }

  void dismissSpeaker(String id) {
    recognizer.dismiss(id);
    _notify();
  }

  void undoSpeaker(String id) {
    recognizer.undo(id);
    _notify();
  }

  /// Runs [link] and says "old name is new name" once if the speaker got a new name.
  void _linkAndNarrate(String id, void Function() link) {
    final before = speakers.speaker(id);
    final oldName = before == null ? null : _spokenName(before);
    link();
    final after = speakers.speaker(id);
    if (after != null && oldName != null && after.name != oldName && _mayNarrate) {
      narrator.rate = settings.speechRate;
      narrator.speak('$oldName is ${after.name}', after.voiceIndex);
      _lastSpokenSpeakerId = after.id;
    }
    _notify();
  }

  void _saveQuietly(Future<void> f) {
    f.catchError((Object e) {
      debugPrint('Saving family voices failed: $e');
    });
  }

  /// Everything said by [id] now belongs to [target], including existing transcript lines.
  void merge(String id, String target) {
    if (id == target) return;
    final targetPersonBefore = speakers.speaker(target)?.personId;
    speakers.merge(id, target);
    // The registry only carries the person id over; also take their name and voice.
    final merged = speakers.speaker(target);
    if (merged != null && merged.personId != null && merged.personId != targetPersonBefore) {
      final person = family.person(merged.personId!);
      if (person != null) {
        speakers.link(merged.id, person);
        recognizer.markLinked(merged.id);
      }
    }
    for (final u in _utterances) {
      if (u.speakerId == id) u.speakerId = target;
    }
    if (_lastSpokenSpeakerId == id) _lastSpokenSpeakerId = target;
    _notify();
  }

  // MARK: Conversation

  /// Takes one line out and returns what [restoreUtterance] needs to put it back, or null
  /// when it is no longer there. A nameless speaker left without lines isn't asked about.
  ({Utterance utterance, int index})? deleteUtterance(int id) {
    final index = _utterances.indexWhere((u) => u.id == id);
    if (index < 0) return null;
    final u = _utterances.removeAt(index);
    _stopIfPlaying(u);
    if (_isUnnamed(u.speakerId) && !_utterances.any((o) => o.speakerId == u.speakerId)) {
      recognizer.dismiss(u.speakerId);
    }
    _notify();
    return (utterance: u, index: index);
  }

  /// Undoes [deleteUtterance]. Does nothing if the line's speaker was removed meanwhile.
  void restoreUtterance(({Utterance utterance, int index}) removed) {
    final u = removed.utterance;
    if (speakers.speaker(u.speakerId) == null || _utterances.any((o) => o.id == u.id)) return;
    // Ids only go up, so the place is right even if other lines came or went.
    final at = _utterances.indexWhere((o) => o.id > u.id);
    _utterances.insert(at < 0 ? _utterances.length : at, u);
    _notify();
  }

  // MARK: Face to face

  /// The side that may talk, also just after its microphone closed: a clip can still come.
  SpokenLanguage? _talking;
  final _languageOf = Expando<SpokenLanguage>();
  Future<void> _talkChange = Future.value();
  Timer? _quietTimer;

  /// How long a talk button stays on when nobody speaks.
  @visibleForTesting
  Duration talkQuietLimit = const Duration(seconds: 8);

  /// The side whose talk button is on, or null.
  SpokenLanguage? get talking => _isListening || _isStarting ? _talking : null;

  /// A talk button was tapped: opens the microphone for [side], or closes it when it was
  /// that side's turn already. Taps are handled one after the other.
  Future<void> talk(SpokenLanguage side) => _talkChange = _talkChange.then((_) async {
        if (_disposed || !settings.faceToFace) return;
        final wasOn = _isListening && _talking == side;
        await _stopAndFlush();
        if (wasOn || _disposed || !settings.faceToFace) return;
        _talking = side;
        unawaited(narrator.stop()); // they answer now
        await start();
        _restartQuietTimer();
      });

  /// Stops listening; what was being said still arrives with its own side's language.
  Future<void> _stopAndFlush() async {
    await stop();
    await Future<void>.delayed(Duration.zero); // flushed asynchronously
  }

  /// The view was turned on or off: nobody is talking in the new one yet.
  void _faceToFaceChanged() {
    unawaited(narrator.stop()); // or its voice would keep the other view's microphone paused
    _talkChange = _talkChange.then((_) async {
      await _stopAndFlush();
      _talking = null;
      _notify();
    });
  }

  void _restartQuietTimer() {
    _quietTimer?.cancel();
    _quietTimer = null;
    if (_talking == null || !_isListening || _isHearingSpeech) return;
    _quietTimer = Timer(talkQuietLimit, () {
      if (_disposed || _talking == null) return;
      if (isMicPausedForSpeech) {
        _restartQuietTimer(); // the app itself is talking
      } else {
        unawaited(stop());
      }
    });
  }

  // MARK: Fixing a line

  bool _fixing = false;
  Future<void>? _fixStarting;
  bool _listenAfterFix = false;

  /// True once "Say it again" opened the mic: from then on, until the Fix screen
  /// closes, no clip is conversation.
  bool _fixMicUsed = false;
  bool _sayingAgain = false;
  AudioChunk? _onceChunk;
  Completer<void>? _onceDone;

  /// True while the Fix screen is open; normal listening waits.
  bool get isFixing => _fixing;

  /// True while the mic is open for "Say it again".
  bool get isSayingAgain => _sayingAgain;

  /// The longest [sayAgain] waits for someone to finish speaking.
  @visibleForTesting
  Duration sayAgainLimit = const Duration(seconds: 15);

  /// The Fix screen opens: listening pauses. What was being said still becomes a line.
  Future<void> beginFix() {
    if (_fixing) return _fixStarting ?? Future.value();
    _fixing = true;
    _listenAfterFix = _isListening;
    _playingUtteranceId = null;
    unawaited(narrator.stop());
    _notify();
    return _fixStarting = () async {
      await stop();
      // The utterance still in progress is flushed onto `chunks` asynchronously.
      await Future<void>.delayed(Duration.zero);
    }();
  }

  /// The Fix screen closes: listening goes on if it was on before.
  Future<void> endFix() async {
    if (!_fixing) return;
    stopSayingAgain();
    await _stopClip();
    await _fixStarting;
    await _onceRunning;
    // endFix may have been called twice, or the app closed meanwhile.
    if (!_fixing || _disposed) return;
    _fixing = false;
    _fixMicUsed = false;
    _fixStarting = null;
    final listen = _listenAfterFix;
    _listenAfterFix = false;
    _notify();
    if (listen) await start();
  }

  /// The mic part of the running [sayAgain].
  Future<void>? _onceRunning;

  /// Listens to one sentence for the Fix screen and translates it. It becomes no line
  /// and teaches no voice. Null when nothing clear was said or the mic can't be used.
  Future<HeardOnce?> sayAgain() async {
    final client = _client();
    if (!_fixing || _sayingAgain || client is! FixHelper) return null;
    final helper = client as FixHelper;
    _sayingAgain = true;
    _onceChunk = null;
    _notify();
    final running = _recordOnce();
    _onceRunning = running;
    await running;
    _onceRunning = null;
    final chunk = _onceChunk;
    _onceChunk = null;
    if (chunk == null || _disposed) return null;
    try {
      return await helper.listenOnce(chunk.toWav());
    } catch (e) {
      debugPrint('Say it again failed: $e');
      return null;
    }
  }

  /// Opens the mic until one clip arrived, [stopSayingAgain] or [sayAgainLimit].
  /// Never throws.
  Future<void> _recordOnce() async {
    final done = Completer<void>();
    _onceDone = done;
    try {
      await _fixStarting;
      await _stopClip();
      await narrator.stop();
      if (!await capture.hasPermission()) {
        _showError(micPermissionMessage, TranslatorErrorAction.openSettingsApp, transient: false);
        return;
      }
      if (done.isCompleted || _disposed) return;
      _fixMicUsed = true;
      capture.sensitivity = settings.sensitivity;
      await capture.start();
      try {
        await done.future.timeout(sayAgainLimit, onTimeout: () {});
      } finally {
        await capture.stop();
        await Future<void>.delayed(Duration.zero); // flushed asynchronously, as above
      }
    } catch (e) {
      debugPrint('Say it again: the mic failed: $e');
    } finally {
      _onceDone = null;
      _sayingAgain = false;
      _notify();
    }
  }

  /// Closes the mic of [sayAgain] early; what was said so far is used.
  void stopSayingAgain() {
    final done = _onceDone;
    if (done != null && !done.isCompleted) done.complete();
  }

  /// Translates typed text for the Fix screen; null when it can't.
  Future<String?> translateForFix(String text, {required bool fromEnglish}) async {
    final client = _client();
    if (client is! FixHelper) return null;
    try {
      final result = await (client as FixHelper).translateText(text, fromEnglish: fromEnglish);
      return result.trim().isEmpty ? null : result.trim();
    } catch (e) {
      debugPrint('Translating the correction failed: $e');
      return null;
    }
  }

  /// Puts the corrected texts on line [id], and remembers them for the next time the same
  /// sentence is heard. Null when the line is gone or [meaning] is blank.
  FixUndo? applyFix(int id,
      {required String said,
      required String meaning,
      required bool fromEnglish,
      required bool remember}) {
    final at = _utterances.indexWhere((u) => u.id == id);
    said = said.trim();
    meaning = meaning.trim();
    if (at < 0 || meaning.isEmpty) return null;
    final old = _utterances[at];
    _stopIfPlaying(old);
    _utterances[at] = Utterance(
      id: old.id,
      speakerId: old.speakerId,
      khmer: fromEnglish ? meaning : said,
      english: fromEnglish ? said : meaning,
      time: old.time,
      fromEnglish: fromEnglish,
      recording: old.recording,
      fixed: true,
    );
    ({Correction added, Correction? replaced})? change;
    if (remember) {
      String real(String text) =>
          text == notUnderstoodCardText || text == untranslatedCardText ? '' : text;
      change = corrections?.remember(
        said: said,
        meaning: meaning,
        fromEnglish: fromEnglish,
        heard: real(old.fromEnglish ? old.english : old.khmer),
        oldMeaning: real(old.fromEnglish ? old.khmer : old.english),
      );
      if (change != null && old.recording != null && recordings != null) {
        unawaited(_keepFixClip(change.added.id, old.recording!));
      }
    }
    _notify();
    return FixUndo._(old, change);
  }

  Future<void> _keepFixClip(int fixId, String recording) async {
    final wav = await recordings!.read(recording);
    if (wav != null) await corrections!.keepClip(fixId, wav);
  }

  /// Takes a correction back: the line reads as before and the fix is forgotten.
  void undoFix(FixUndo undo) {
    final change = undo._change;
    if (change != null) corrections?.undoRemember(change);
    final old = undo._old;
    final at = _utterances.indexWhere((u) => u.id == old.id);
    if (at >= 0) {
      _stopIfPlaying(_utterances[at]);
      _utterances[at] = Utterance(
        id: old.id,
        speakerId: _utterances[at].speakerId, // may have been merged meanwhile
        khmer: old.khmer,
        english: old.english,
        time: old.time,
        fromEnglish: old.fromEnglish,
        recording: old.recording,
        fixed: old.fixed,
      );
    }
    _notify();
  }

  /// Whether the sound of [u] was kept and can be played.
  bool canHear(Utterance u) => u.recording != null && recordings != null && clipPlayer != null;

  /// Plays the kept sound of [u] on the tablet speaker.
  Future<void> hearClip(Utterance u) async {
    if (!canHear(u) || _sayingAgain) return;
    await narrator.stop();
    await _stopClip();
    final wav = await recordings!.read(u.recording!);
    if (wav == null || _sayingAgain || !_fixing || _disposed) return;
    try {
      await clipPlayer!.play(Stream.value(wavToSamples(wav)), 16000,
          onTabletSpeaker: true, offHeadphones: false);
    } catch (e) {
      debugPrint('Playing the line failed: $e');
    }
  }

  Future<void> _stopClip() async {
    try {
      await clipPlayer?.stop();
    } catch (e) {
      debugPrint('Stopping the line failed: $e');
    }
  }

  /// How many lines [id] has said.
  int lineCount(String id) => _utterances.where((u) => u.speakerId == id).length;

  /// Speakers nobody named or recognised: "Speaker 3" and the like, never the user.
  List<Speaker> get unnamedSpeakers => [
        for (final s in speakers.speakers)
          if (_isUnnamed(s.id)) s,
      ];

  bool _isUnnamed(String id) {
    final s = speakers.speaker(id);
    return s != null && s.id != speakers.meSpeakerId && s.personId == null && speakers.hasDefaultName(s.id);
  }

  /// Takes [id] and everything they said out of the conversation. A saved person stays saved.
  void removeSpeaker(String id) {
    if (id == speakers.meSpeakerId || speakers.speaker(id)?.id != id) return;
    for (final u in _utterances.where((u) => u.speakerId == id)) {
      _stopIfPlaying(u);
    }
    _utterances.removeWhere((u) => u.speakerId == id);
    recognizer.forgetSpeaker(id);
    speakers.remove(id);
    if (_lastSpokenSpeakerId == id) _lastSpokenSpeakerId = null;
    _notify();
  }

  /// Takes out every speaker in [unnamedSpeakers] with their lines.
  void removeUnnamedSpeakers() {
    for (final s in unnamedSpeakers) {
      removeSpeaker(s.id);
    }
  }

  void _stopIfPlaying(Utterance u) {
    if (_playingUtteranceId != u.id) return;
    narrator.stop();
    _playingUtteranceId = null;
  }

  void clearConversation() {
    _generation++;
    _saveTimer?.cancel();
    _saveTimer = null;
    if (conversation != null) unawaited(conversation!.delete());
    if (recordings != null) unawaited(recordings!.deleteAll());
    _queue.clear();
    // Any in-flight request finishes in the background and its result is ignored.
    _workerRunning = false;
    _isProcessing = false;
    _utterances.clear();
    speakers.reset();
    recognizer.reset();
    _dismissAfterResolve = const {};
    _seedMe();
    narrator.stop();
    _playingUtteranceId = null;
    _lastSpokenSpeakerId = null;
    _recomputePending();
  }

  /// Plain-text transcript, one line per utterance: "Name: English (Khmer)".
  String get transcriptText => _utterances.map((u) {
        final name = speakers.speaker(u.speakerId)?.name ?? u.speakerId;
        if (u.khmer.isEmpty) return '$name: ${u.english}';
        return '$name: ${u.english} (${u.khmer})';
      }).join('\n');

  // MARK: Settings

  // MARK: Errors

  void dismissError() {
    _clearError();
    _notify();
  }

  void _clearError() {
    _errorMessage = null;
    _errorAction = null;
    _errorIsTransient = false;
  }

  void _showError(String message, TranslatorErrorAction? action, {required bool transient}) {
    _errorMessage = message;
    _errorAction = action;
    _errorIsTransient = transient;
    _notify();
  }

  void _report(Object error) {
    final info = describe(error);
    _showError(info.message, info.action, transient: info.transient);
  }

  /// A short, human explanation of an error (for inline messages in Settings/onboarding).
  String userMessage(Object error) => describe(error).message;

  ({String message, TranslatorErrorAction? action, bool transient}) describe(Object error) {
    if (error is TimeoutException) {
      return (
        message: 'Translation took too long, so one clip was skipped. Still listening.',
        action: null,
        transient: true,
      );
    }
    // The model loader reports missing model files as a StateError.
    if (error is StateError && error.message.startsWith('Offline models')) {
      return (message: error.message, action: null, transient: false);
    }
    return (
      message: 'Could not translate that clip. Still listening.',
      action: null,
      transient: true,
    );
  }

  static String _describePlain(Object error) {
    var text = error.toString();
    for (final prefix in ['Exception: ', 'ClientException: ', 'PlatformException']) {
      if (text.startsWith(prefix)) text = text.substring(prefix.length);
    }
    return text.trim();
  }

  // MARK: Status line

  static String tapVerbFor(TargetPlatform p) =>
      (p == TargetPlatform.windows || p == TargetPlatform.macOS || p == TargetPlatform.linux) ? 'Click' : 'Tap';

  void _updateStatus() {
    final pending = _pendingCount;
    final tap = tapVerbFor(platform);
    String text;
    if (_isStarting) {
      text = 'Starting microphone…';
    } else if (_isListening) {
      if (capture.paused) {
        text = pending > 0 ? 'Speaking translation… ($pending waiting)' : 'Speaking translation…';
      } else if (pending > 4) {
        text = 'Catching up — $pending clips waiting…';
      } else if (pending > 0) {
        text = _isHearingSpeech ? 'Hearing speech · translating $pending…' : 'Translating $pending…';
      } else if (_isHearingSpeech) {
        text = 'Hearing speech…';
      } else {
        text = 'Listening…';
      }
    } else if (pending > 0) {
      text = 'Finishing $pending…';
    } else if (_utterances.isEmpty) {
      text = '$tap to start listening';
    } else {
      text = 'Paused — ${tap.toLowerCase()} to keep listening';
    }
    if (_isListening && settings.keepSound && recordings != null) {
      text = '$text · keeping the sound';
    }
    _statusText = text;
  }

  void _notify() {
    if (_disposed) return;
    notifyListeners();
    _scheduleSave();
  }

  /// A moment after each change, the conversation is written. Without a store
  /// nothing is scheduled.
  void _scheduleSave() {
    if (conversation == null || _saveTimer != null || _disposed) return;
    _saveTimer = Timer(const Duration(seconds: 1), () {
      _saveTimer = null;
      unawaited(_writeSave());
    });
  }

  Future<void> _writeSave({bool sweep = false}) async {
    final store = conversation;
    if (store == null || _disposed) return;
    // Only speakers a line still uses, following merges to the live speaker.
    final used = <String>{
      for (final u in _utterances) speakers.speaker(u.speakerId)?.id ?? u.speakerId,
    };
    final saved = SavedConversation(
      speakers: [
        for (final s in speakers.speakers)
          if (used.contains(s.id))
            SavedSpeaker(
              id: s.id,
              name: s.name,
              colorIndex: s.colorIndex,
              voiceIndex: s.voiceIndex,
              personId: s.personId,
              lastHeard: s.lastHeard,
            ),
      ],
      lines: [
        for (final u in _utterances)
          SavedLine(
            speakerId: u.speakerId,
            khmer: u.khmer,
            english: u.english,
            time: u.time,
            fromEnglish: u.fromEnglish,
            recording: u.recording,
            fixed: u.fixed,
          ),
      ],
      nextSpeakerNumber: speakers.nextNumber,
    );
    // Queued before any wait: a later clip or a clear must come after this list of
    // lines, or the clip would be swept away, or the cleared lines written again.
    final synced = recordings?.sync(saved, sweep: sweep);
    await store.write(saved);
    await synced;
  }

  /// Writes the conversation at once, skipping the waiting save timer.
  Future<void> saveNow() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    await _writeSave(sweep: true);
  }

  /// The app went to the background: save before it may be killed.
  void _onBackground() => unawaited(saveNow());

  @override
  void dispose() {
    _disposed = true;
    stopSayingAgain();
    _generation++;
    _quietTimer?.cancel();
    _unpauseTimer?.cancel();
    _saveTimer?.cancel();
    _lifecycle?.dispose();
    for (final s in _subs) {
      s.cancel();
    }
    speakers.removeListener(_forwardChange);
    family.removeListener(_forwardChange);
    corrections?.removeListener(_forwardChange);
    recognizer.removeListener(_recognizerChanged);
    recognizer.dispose();
    narrator.removeListener(_narratorChanged);
    settings.removeListener(_settingsChanged);
    if (_isListening) _wakelock(false);
    capture.dispose();
    routes.dispose();
    narrator.dispose();
    levelListenable.dispose();
    super.dispose();
  }
}
