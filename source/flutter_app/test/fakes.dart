import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:khmer_translator/ai/ondevice/early_work.dart';
import 'package:khmer_translator/ai/ondevice/fix_helper.dart';
import 'package:khmer_translator/ai/translation_types.dart';
import 'package:khmer_translator/app/translator_controller.dart';
import 'package:khmer_translator/audio/audio_chunk.dart';
import 'package:khmer_translator/audio/capture_service.dart';
import 'package:khmer_translator/audio/output_route.dart';
import 'package:khmer_translator/storage/conversation_store.dart';
import 'package:khmer_translator/storage/correction_store.dart';
import 'package:khmer_translator/storage/family_store.dart';
import 'package:khmer_translator/storage/recording_store.dart';
import 'package:khmer_translator/storage/settings.dart';
import 'package:khmer_translator/tts/narrator.dart';
import 'package:khmer_translator/tts/offline_speech_engine.dart';

class FakeCapture implements CaptureService {
  final chunkController = StreamController<AudioChunk>.broadcast();
  final earlyChunkController = StreamController<AudioChunk>.broadcast();
  final earlyCancelledController = StreamController<void>.broadcast();
  final levelController = StreamController<double>.broadcast();
  final speechController = StreamController<bool>.broadcast();
  final errorController = StreamController<Object>.broadcast();
  bool permission = true;
  bool running = false;

  @override
  Stream<AudioChunk> get chunks => chunkController.stream;
  @override
  Stream<AudioChunk> get earlyChunks => earlyChunkController.stream;
  @override
  Stream<void> get earlyCancelled => earlyCancelledController.stream;
  @override
  Stream<double> get levels => levelController.stream;
  @override
  Stream<bool> get speechActivity => speechController.stream;
  @override
  Stream<Object> get errors => errorController.stream;
  @override
  double sensitivity = 0.5;
  @override
  bool paused = false;
  @override
  bool get isRunning => running;
  @override
  Future<bool> hasPermission() async => permission;
  @override
  Future<void> start() async => running = true;
  @override
  Future<void> stop() async => running = false;
  @override
  Future<void> dispose() async {}
}

class FakeRoutes implements OutputRouteService {
  FakeRoutes([this.route = const OutputRoute(RouteKind.speaker, 'Phone speaker')]);
  OutputRoute route;
  final controller = StreamController<OutputRoute>.broadcast();

  @override
  Stream<OutputRoute> get changes => controller.stream;
  @override
  Future<OutputRoute> current() async => route;
  @override
  OutputRoute? get last => route;
  @override
  void dispose() {}
}

class FakeNarrator extends Narrator {
  final spoken = <String>[];

  /// One entry per spoken line: text plus whether it was Khmer and forced to the
  /// built-in speaker.
  final lines = <FakeSpokenLine>[];

  /// Languages the fake can speak; Khmer false by default like a plain flutter_tts setup.
  bool canSpeakEnglish = true;
  bool canSpeakKhmer = false;

  /// When true, lines stay "being spoken" until [finishAll]; otherwise each finishes at once.
  bool holdLines = false;
  final List<VoidCallback?> _unfinished = [];

  /// How many times [stop] was called.
  int stops = 0;

  /// Tracks the tablet-speaker state of the last line; [speak] below sets it.
  bool _onTablet = false;

  @override
  bool get isSpeakingOnTabletSpeaker => _onTablet;

  /// Finishes every held line, in order (their `onDone` callbacks run).
  void finishAll() {
    final done = List.of(_unfinished);
    _unfinished.clear();
    for (final d in done) {
      d?.call();
    }
  }

  /// Finishes only the held line at [index] (its `onDone` runs); later lines stay held.
  void finishHeld(int index) {
    final d = _unfinished[index];
    _unfinished.removeAt(index);
    d?.call();
  }

  /// When set, [init] waits for it, like a voice that is still loading.
  Future<void>? loading;

  @override
  Future<void> init() async => loading;
  @override
  bool canSpeak({required bool khmer}) => khmer ? canSpeakKhmer : canSpeakEnglish;
  @override
  Future<void> speak(String text, int voiceIndex,
      {VoidCallback? onDone, bool khmer = false, bool onTabletSpeaker = false}) async {
    spoken.add(text);
    lines.add(FakeSpokenLine(text, khmer: khmer, onTabletSpeaker: onTabletSpeaker));
    _onTablet = onTabletSpeaker;
    if (holdLines) {
      _unfinished.add(onDone);
    } else {
      onDone?.call();
    }
  }
  @override
  Future<void> stop() async {
    stops++;
    _onTablet = false;
  }
}

class FakeSpokenLine {
  FakeSpokenLine(this.text, {required this.khmer, required this.onTabletSpeaker});
  final String text;
  final bool khmer;
  final bool onTabletSpeaker;
}

class FakeTranslation implements TranslationService, EarlyTranslator, FixHelper {
  /// What was asked for early: the clips' bytes, and null for each cancel.
  final List<Uint8List?> early = [];

  @override
  final ValueNotifier<String> partialEnglish = ValueNotifier('');

  @override
  void prepare(Uint8List chunkWav) => early.add(chunkWav);

  @override
  void cancelPrepared() => early.add(null);

  FakeTranslation(this.result);
  Object result; // List<TranslatedSegment> or an exception to throw

  /// What [listenOnce] answers, or null when nothing clear was heard.
  HeardOnce? heardOnce;

  /// What [translateText] answers.
  String textTranslation = '';

  /// The bytes of each [listenOnce] call.
  final List<Uint8List> onceClips = [];

  @override
  Future<HeardOnce?> listenOnce(Uint8List wav) async {
    onceClips.add(wav);
    return heardOnce;
  }

  @override
  Future<String> translateText(String text, {required bool fromEnglish}) async =>
      textTranslation;

  /// An [IdentifyResult] or an exception to throw.
  Object identifyResult = const IdentifyResult(null, MatchConfidence.low);

  /// When set, identify waits for this before answering.
  Completer<void>? identifyGate;

  /// Candidate labels of each identify call.
  final List<List<String>> identifyCalls = [];

  /// When true, each translate call waits for its completer in [pendingTranslations].
  bool gateTranslations = false;
  final List<Completer<void>> pendingTranslations = [];

  @override
  Future<IdentifyResult> identify({
    required Uint8List unknownWav,
    required List<SpeakerReference> candidates,
  }) async {
    identifyCalls.add([for (final c in candidates) c.label]);
    final gate = identifyGate;
    if (gate != null) await gate.future;
    final r = identifyResult;
    if (r is IdentifyResult) return r;
    throw r;
  }

  @override
  Future<List<TranslatedSegment>> translate({
    required Uint8List chunkWav,
    required double chunkDuration,
    required List<SpeakerReference> references,
    required List<String> recentContext,
  }) async {
    if (gateTranslations) {
      final c = Completer<void>();
      pendingTranslations.add(c);
      await c.future;
    }
    final r = result;
    if (r is List<TranslatedSegment>) return r;
    throw r;
  }
}

class Harness {
  Harness({
    Object? translation,
    TargetPlatform platform = TargetPlatform.android,
    FamilyStore? family,
    DateTime Function()? clock,
    ConversationStore? conversation,
    SavedConversation? saved,
    RecordingStore? recordings,
    CorrectionStore? corrections,
    SpeechPlayer? clipPlayer,
  })  : translation = FakeTranslation(translation ?? <TranslatedSegment>[]) {
    controller = TranslatorController(
      settings: AppSettings.inMemory(),
      capture: capture,
      routes: routes,
      narrator: narrator,
      family: family,
      translationFactory: () => this.translation,
      setWakelock: (_) async {},
      platform: platform,
      clock: clock,
      conversation: conversation,
      saved: saved,
      recordings: recordings,
      corrections: corrections,
      clipPlayer: clipPlayer,
    );
  }

  final capture = FakeCapture();
  final routes = FakeRoutes();
  final narrator = FakeNarrator();
  final FakeTranslation translation;
  late final TranslatorController controller;
}
