import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/ondevice/model_store.dart';
import 'package:khmer_translator/tts/khmer_voice.dart';
import 'package:khmer_translator/tts/offline_speech_engine.dart';

/// Records what was synthesized and plays clips on demand.
class FakeSynthesizer implements SpeechSynthesizer {
  final List<String> calls = [];
  final Set<String> failOn = {};
  Duration delay = Duration.zero;

  @override
  Stream<SpeechSlice> synthesize(
    String text, {
    required bool khmer,
    required double speed,
  }) async* {
    calls.add('$khmer:$text:$speed');
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    if (failOn.contains(text)) throw StateError('synth failed: $text');
    yield (samples: Float32List(10), sampleRate: 22050, canStart: true);
  }
}

/// Records play calls; [gate] decides when each play completes.
class FakePlayer implements SpeechPlayer {
  /// Per play call, the slices it was given so far.
  final List<List<Float32List>> played = [];
  final List<bool> speakerFlags = [];
  final List<Completer<bool>> gates = [];
  int stopCalls = 0;
  final List<bool> offHeadphonesFlags = [];

  @override
  Future<bool> play(Stream<Float32List> slices, int sampleRate,
      {required bool onTabletSpeaker, required bool offHeadphones}) {
    offHeadphonesFlags.add(offHeadphones);
    final got = <Float32List>[];
    played.add(got);
    slices.listen(got.add);
    speakerFlags.add(onTabletSpeaker);
    final gate = Completer<bool>();
    gates.add(gate);
    return gate.future;
  }

  /// Lets the current play complete with [heard].
  void finishPlay({bool heard = true}) => gates.removeAt(0).complete(heard);

  @override
  Future<void> stop() async {
    stopCalls++;
    while (gates.isNotEmpty) {
      gates.removeAt(0).complete(false);
    }
  }
}

Future<OnDeviceModelStore> makeStore({required bool khmer, required bool english}) async {
  final temp = await Directory.systemTemp.createTemp('speech_engine_test');
  addTearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });
  Future<void> write(String rel) async {
    final file = File('${temp.path}${Platform.pathSeparator}$rel');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(List.filled(10, 7));
  }

  await write('sota/encoder.int8.onnx');
  await write('sota/tokens.json');
  await write('nllb/encoder_model_quantized.onnx');
  await write('nllb/decoder_kv.onnx');
  await write('nllb/tokenizer.json');
  await write('speaker/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx');
  if (khmer) {
    await write('tts/km/plan.onnx');
    await write('tts/km/sound-fixed.onnx');
    await write('tts/km/tokens.txt');
  }
  if (english) {
    await write('tts/en/model.onnx');
    await write('tts/en/tokens.txt');
    await write('tts/en/espeak-ng-data/phontab');
  }
  return OnDeviceModelStore(temp);
}

OfflineSpeechEngine engine({
  required FakeSynthesizer synth,
  required FakePlayer player,
  required bool khmer,
  required bool english,
}) {
  return OfflineSpeechEngine(
    store: () async => makeStore(khmer: khmer, english: english),
    synthesizer: synth,
    player: player,
  );
}

void main() {
  test('load twice is safe and finds the voices', () async {
    final synth = FakeSynthesizer();
    final player = FakePlayer();
    final e = engine(synth: synth, player: player, khmer: true, english: true);
    expect(e.canSpeak(khmer: true), isFalse);
    await e.load();
    await e.load();
    expect(e.canSpeak(khmer: true), isTrue);
    expect(e.canSpeak(khmer: false), isTrue);
  });

  test('load without voice files never throws and canSpeak stays false', () async {
    final e = engine(
      synth: FakeSynthesizer(),
      player: FakePlayer(),
      khmer: false,
      english: false,
    );
    await e.load();
    expect(e.canSpeak(khmer: true), isFalse);
    expect(e.canSpeak(khmer: false), isFalse);
  });

  test('parts are spoken in order', () async {
    final synth = FakeSynthesizer();
    final player = FakePlayer();
    final e = engine(synth: synth, player: player, khmer: true, english: true);
    await e.load();

    final speaking = e.speak('បាទ។ ទេ។', khmer: true, speed: 1, onTabletSpeaker: false);
    await pumpEventQueue();
    expect(player.played.length, 1);
    player.finishPlay();
    await pumpEventQueue();
    expect(player.played.length, 2);
    player.finishPlay();
    await speaking;
    expect(synth.calls, ['true:បាទ:1.0', 'true:ទេ:1.0']);
    expect(player.played.length, 2);
  });

  test('the next part is prepared while the current one plays', () async {
    final synth = FakeSynthesizer();
    final player = FakePlayer();
    final e = engine(synth: synth, player: player, khmer: true, english: true);
    await e.load();

    final speaking = e.speak('បាទ។ ទេ។', khmer: true, speed: 1, onTabletSpeaker: false);
    await pumpEventQueue();
    // Part 1 plays; part 2 must already be synthesized.
    expect(synth.calls, ['true:បាទ:1.0', 'true:ទេ:1.0']);
    player.finishPlay();
    await pumpEventQueue();
    player.finishPlay();
    await speaking;
    expect(player.played.length, 2);
  });

  test('stop mid-part ends playback and drops the rest', () async {
    final synth = FakeSynthesizer();
    final player = FakePlayer();
    final e = engine(synth: synth, player: player, khmer: true, english: true);
    await e.load();

    final speaking = e.speak('បាទ។ ទេ។', khmer: true, speed: 1, onTabletSpeaker: false);
    await pumpEventQueue();
    expect(player.played.length, 1);
    await e.stop();
    await speaking;
    expect(player.stopCalls, 1);
    expect(player.played.length, 1); // second part never played
    expect(synth.calls.length, lessThanOrEqualTo(2));
  });

  test('speak after stop works', () async {
    final synth = FakeSynthesizer();
    final player = FakePlayer();
    final e = engine(synth: synth, player: player, khmer: true, english: true);
    await e.load();

    final first = e.speak('បាទ។', khmer: true, speed: 1, onTabletSpeaker: false);
    await pumpEventQueue();
    await e.stop();
    await first;

    final second = e.speak('ទេ។', khmer: true, speed: 1, onTabletSpeaker: false);
    await pumpEventQueue();
    expect(player.played.length, 2);
    player.finishPlay();
    await second;
    expect(synth.calls, contains('true:ទេ:1.0'));
  });

  test('one part failing to synthesize does not stop the others', () async {
    final synth = FakeSynthesizer()..failOn.add('ទេ');
    final player = FakePlayer();
    final e = engine(synth: synth, player: player, khmer: true, english: true);
    await e.load();

    final speaking = e.speak('បាទ។ ទេ។', khmer: true, speed: 1, onTabletSpeaker: false);
    await pumpEventQueue();
    player.finishPlay();
    await speaking;
    expect(player.played.length, 1); // only the good part played
    expect(synth.calls, ['true:បាទ:1.0', 'true:ទេ:1.0']);
  });

  test('Latin parts are skipped without the English voice', () async {
    final synth = FakeSynthesizer();
    final player = FakePlayer();
    final e = engine(synth: synth, player: player, khmer: true, english: false);
    await e.load();
    expect(e.canSpeak(khmer: false), isFalse);

    final speaking = e.speak('លោក Miller និយាយ', khmer: true, speed: 1, onTabletSpeaker: false);
    await pumpEventQueue();
    expect(player.played.length, 1);
    player.finishPlay();
    await pumpEventQueue();
    expect(player.played.length, 2);
    player.finishPlay();
    await speaking;
    expect(synth.calls, ['true:លោក:1.0', 'true:និយាយ:1.0']);
  });

  test('a Khmer line, with its Latin names, is kept off headphones; English is not', () async {
    final player = FakePlayer();
    final e = engine(synth: FakeSynthesizer(), player: player, khmer: true, english: true);
    await e.load();
    for (final (text, khmer) in [('លោក Miller', true), ('Hello.', false)]) {
      final speaking = e.speak(text, khmer: khmer, speed: 1, onTabletSpeaker: khmer);
      await pumpEventQueue();
      while (player.gates.any((g) => !g.isCompleted)) {
        player.gates.firstWhere((g) => !g.isCompleted).complete(true);
        await pumpEventQueue();
      }
      await speaking;
    }
    expect(player.offHeadphonesFlags, [true, true, false]);
  });

  test('onTabletSpeaker is passed to the player', () async {
    final synth = FakeSynthesizer();
    final player = FakePlayer();
    final e = engine(synth: synth, player: player, khmer: true, english: true);
    await e.load();

    final speaking = e.speak('បាទ។', khmer: true, speed: 1, onTabletSpeaker: true);
    await pumpEventQueue();
    expect(player.speakerFlags, [true]);
    player.finishPlay();
    await speaking;
  });

  test('playing the same text again does not synthesize it again', () async {
    final synth = FakeSynthesizer();
    final player = FakePlayer();
    final e = engine(synth: synth, player: player, khmer: true, english: true);
    await e.load();
    for (var i = 0; i < 2; i++) {
      final speaking = e.speak('Hello.', khmer: false, speed: 1, onTabletSpeaker: false);
      await pumpEventQueue();
      expect(player.played[i], hasLength(1));
      player.finishPlay();
      await speaking;
    }
    expect(synth.calls, ['false:Hello.:1.0']);
  });

  group('sound that arrives in slices', () {
    late SlicedSynthesizer synth;
    late FakePlayer player;
    late OfflineSpeechEngine e;
    setUp(() async {
      synth = SlicedSynthesizer();
      player = FakePlayer();
      e = OfflineSpeechEngine(
        store: () async => makeStore(khmer: true, english: true),
        synthesizer: synth,
        player: player,
      );
      await e.load();
    });

    test('playback waits for canStart, then gets every slice in order', () async {
      final speaking = e.speak('Hello.', khmer: false, speed: 1, onTabletSpeaker: false);
      synth.add(1, canStart: false);
      await pumpEventQueue();
      expect(player.played, isEmpty);
      synth.add(2, canStart: true);
      await pumpEventQueue();
      expect(player.played.single.map((s) => s.first), [1, 2]);
      synth.add(3, canStart: true);
      await pumpEventQueue();
      expect(player.played.single.map((s) => s.first), [1, 2, 3]);
      await synth.slices.close();
      await pumpEventQueue();
      player.finishPlay();
      await speaking;
    });

    test('stop before the sound is ready plays nothing, and it can be played later', () async {
      final speaking = e.speak('Hello.', khmer: false, speed: 1, onTabletSpeaker: false);
      synth.add(1, canStart: false);
      await pumpEventQueue();
      await e.stop();
      await speaking;
      expect(player.played, isEmpty);

      synth.slices = StreamController();
      final again = e.speak('Hello.', khmer: false, speed: 1, onTabletSpeaker: false);
      synth.add(5, canStart: true);
      await synth.slices.close();
      await pumpEventQueue();
      expect(player.played.single.map((s) => s.first), [5]); // nothing of the stopped one
      player.finishPlay();
      await again;
    });
  });
}

/// Gives out the slices the test adds.
class SlicedSynthesizer implements SpeechSynthesizer {
  StreamController<SpeechSlice> slices = StreamController();

  void add(double value, {required bool canStart}) => slices
      .add((samples: Float32List.fromList([value]), sampleRate: 22050, canStart: canStart));

  @override
  Stream<SpeechSlice> synthesize(String text, {required bool khmer, required double speed}) =>
      slices.stream;
}
