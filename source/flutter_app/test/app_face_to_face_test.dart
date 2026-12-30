import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/ondevice/language_lock.dart';
import 'package:khmer_translator/ai/translation_types.dart';
import 'package:khmer_translator/app/heat_guard.dart';
import 'package:khmer_translator/app/translator_controller.dart';
import 'package:khmer_translator/audio/audio_chunk.dart';
import 'package:khmer_translator/storage/settings.dart';

import 'fakes.dart';

/// Notes the language each clip was handed over with.
class _LockingTranslation extends FakeTranslation implements LanguageLock {
  _LockingTranslation() : super(<TranslatedSegment>[]);

  SpokenLanguage? _only;
  final List<SpokenLanguage?> translated = [];
  final List<SpokenLanguage?> prepared = [];

  @override
  set onlyLanguage(SpokenLanguage? value) => _only = value;

  @override
  void prepare(Uint8List chunkWav) => prepared.add(_only);

  @override
  Future<List<TranslatedSegment>> translate({
    required Uint8List chunkWav,
    required double chunkDuration,
    required List<SpeakerReference> references,
    required List<String> recentContext,
  }) {
    translated.add(_only);
    return super.translate(
        chunkWav: chunkWav,
        chunkDuration: chunkDuration,
        references: references,
        recentContext: recentContext);
  }
}

/// Hands out the sentence in progress when it is stopped, like the real one.
class _FlushingCapture extends FakeCapture {
  AudioChunk? inProgress;

  @override
  Future<void> stop() async {
    final chunk = inProgress;
    inProgress = null;
    if (chunk != null) chunkController.add(chunk);
    await super.stop();
  }
}

AudioChunk _clip() => AudioChunk(samples: Int16List(16000), startedAt: DateTime(2026));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _LockingTranslation translation;
  late _FlushingCapture capture;
  late TranslatorController c;

  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

  setUp(() async {
    translation = _LockingTranslation();
    capture = _FlushingCapture();
    c = TranslatorController(
      settings: AppSettings.inMemory(),
      capture: capture,
      routes: FakeRoutes(),
      narrator: FakeNarrator(),
      translationFactory: () => translation,
      setWakelock: (_) async {},
      platform: TargetPlatform.android,
    );
    await c.init();
    c.settings.faceToFace = true;
    await settle();
  });
  tearDown(() => c.dispose());

  test('a talk button turns its side on, and off again', () async {
    await c.talk(SpokenLanguage.english);
    expect(c.talking, SpokenLanguage.english);
    expect(capture.running, isTrue);
    await c.talk(SpokenLanguage.english);
    expect(c.talking, isNull);
    expect(capture.running, isFalse);
  });

  test('the other button takes over, and the words before it keep their language', () async {
    await c.talk(SpokenLanguage.english);
    capture.inProgress = _clip();
    await c.talk(SpokenLanguage.khmer);
    expect(c.talking, SpokenLanguage.khmer);
    capture.chunkController.add(_clip());
    await settle();
    expect(translation.translated, [SpokenLanguage.english, SpokenLanguage.khmer]);
  });

  test('a sentence still waiting keeps its language when the side changes', () async {
    translation.gateTranslations = true;
    await c.talk(SpokenLanguage.english);
    capture.chunkController.add(_clip());
    capture.chunkController.add(_clip());
    await settle();
    await c.talk(SpokenLanguage.khmer);
    translation.pendingTranslations.first.complete();
    await settle();
    expect(translation.translated, [SpokenLanguage.english, SpokenLanguage.english]);
    translation.pendingTranslations.last.complete();
  });

  test('early work knows the language too', () async {
    await c.talk(SpokenLanguage.khmer);
    capture.earlyChunkController.add(_clip());
    await settle();
    expect(translation.prepared, [SpokenLanguage.khmer]);
  });

  test('quick taps on both buttons end with the last one', () async {
    unawaited(c.talk(SpokenLanguage.english));
    unawaited(c.talk(SpokenLanguage.khmer));
    await c.talk(SpokenLanguage.english);
    expect(c.talking, SpokenLanguage.english);
  });

  test('turning the view off stops listening and lets the models tell again', () async {
    await c.talk(SpokenLanguage.khmer);
    capture.inProgress = _clip();
    c.settings.faceToFace = false;
    await settle();
    expect(capture.running, isFalse);
    await c.start();
    capture.chunkController.add(_clip());
    await settle();
    expect(translation.translated, [SpokenLanguage.khmer, null]);
    expect(c.talking, isNull);
    await c.talk(SpokenLanguage.khmer);
    expect(c.talking, isNull, reason: 'the buttons belong to the view');
  });

  test('a button nobody speaks after goes off, but not while someone speaks', () async {
    c.talkQuietLimit = const Duration(milliseconds: 60);
    await c.talk(SpokenLanguage.english);
    capture.speechController.add(true);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(c.talking, SpokenLanguage.english);
    capture.speechController.add(false);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(c.talking, isNull);
  });

  test('fixing a line gives the turn back afterwards', () async {
    await c.talk(SpokenLanguage.khmer);
    await c.beginFix();
    expect(c.talking, isNull);
    await c.endFix();
    expect(c.talking, SpokenLanguage.khmer);
  });

  test('the heat guard waits for severe heat and for real cooling', () async {
    int? status = 2;
    final guard = HeatGuard(read: () async => status);
    Future<bool> at(int? s) async {
      status = s;
      await guard.check();
      return guard.isHot.value;
    }

    expect(await at(2), isFalse);
    expect(await at(3), isTrue);
    expect(await at(2), isTrue);
    expect(await at(null), isTrue);
    expect(await at(1), isFalse);
  });
}
