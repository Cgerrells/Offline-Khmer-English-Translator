import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/translation_types.dart';
import 'package:khmer_translator/audio/audio_chunk.dart';
import 'package:khmer_translator/storage/conversation_store.dart';
import 'package:khmer_translator/storage/family_store.dart';
import 'package:khmer_translator/storage/recording_store.dart';

import 'fakes.dart';

Int16List _voice(double seconds, int seed) =>
    Int16List.fromList(List.generate((seconds * 16000).round(), (i) => (i * seed) % 2000 - 1000));

final DateTime _t1 = DateTime(2024, 5, 6, 7, 8, 9, 111);
final DateTime _t2 = DateTime(2024, 5, 6, 7, 9, 10, 222);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late Directory recDir;
  late ConversationStore store;
  late RecordingStore recordings;
  final harnesses = <Harness>[];

  setUp(() {
    dir = Directory.systemTemp.createTempSync('app_recordings_test');
    recDir = Directory('${dir.path}${Platform.pathSeparator}recordings');
    store = ConversationStore(file: File('${dir.path}${Platform.pathSeparator}conversation.json'));
    recordings = RecordingStore(directory: recDir);
  });

  tearDown(() async {
    for (final h in harnesses) {
      h.controller.dispose();
    }
    harnesses.clear();
    // Queued store calls may still be writing.
    await Future<void>.delayed(const Duration(milliseconds: 200));
    if (dir.existsSync()) {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  Future<Harness> open() async {
    final h = Harness(
      family: FamilyStore.inMemory(),
      conversation: store,
      recordings: recordings,
      saved: await store.read(),
    );
    harnesses.add(h);
    await h.controller.init();
    await h.controller.start();
    return h;
  }

  /// Waits for the store's queued calls: a refused name writes nothing but takes its turn.
  Future<void> settle() => recordings.add('../refused', Uint8List(0));

  Future<AudioChunk> say(Harness h, List<TranslatedSegment> segments, DateTime at, {int seed = 37}) async {
    h.translation.result = segments;
    final chunk = AudioChunk(samples: _voice(2, seed), startedAt: at);
    h.capture.chunkController.add(chunk);
    await pumpEventQueue();
    await settle();
    return chunk;
  }

  List<File> wavs() => recDir
      .listSync()
      .whereType<File>()
      .where((f) => f.path.endsWith('.wav'))
      .toList();

  List<Map<String, Object?>> linesJson() {
    final f = File('${recDir.path}${Platform.pathSeparator}lines.json');
    if (!f.existsSync()) return [];
    final decoded = jsonDecode(f.readAsStringSync()) as Map;
    return ((decoded['lines']) as List).cast<Map<String, Object?>>();
  }

  test('off by default: nothing is written', () async {
    final h = await open();
    expect(h.controller.settings.keepSound, isFalse);
    await say(h, [TranslatedSegment(speaker: 'NEW1', khmer: '', english: 'One')], _t1);
    await h.controller.saveNow();
    await settle();
    expect(recDir.existsSync(), isFalse);
  });

  test('on: one WAV per clip, bytes equal chunk.toWav(), and lines.json has the line', () async {
    final h = await open();
    h.controller.settings.keepSound = true;
    final chunk = await say(h, [TranslatedSegment(speaker: 'NEW1', khmer: '', english: 'One')], _t1);
    await h.controller.saveNow();
    await settle();

    final name = RecordingStore.nameFor(_t1);
    final wav = File('${recDir.path}${Platform.pathSeparator}$name');
    expect(wav.existsSync(), isTrue);
    expect(await wav.readAsBytes(), chunk.toWav());
    expect(wavs(), hasLength(1));

    final lines = linesJson();
    expect(lines, hasLength(1));
    expect(lines.single['english'], 'One');
    expect(lines.single['recording'], name);
    expect(h.controller.utterances.single.recording, name);
  });

  test('a clip with two people gives two lines with the same recording', () async {
    final h = await open();
    h.controller.settings.keepSound = true;
    await say(h, [
      TranslatedSegment(speaker: 'NEW1', khmer: '', english: 'One'),
      TranslatedSegment(speaker: 'NEW2', khmer: '', english: 'Two'),
    ], _t1);
    await h.controller.saveNow();
    await settle();

    expect(h.controller.utterances, hasLength(2));
    final name = RecordingStore.nameFor(_t1);
    expect(h.controller.utterances.map((u) => u.recording), [name, name]);
    expect(wavs(), hasLength(1));
    expect(linesJson().map((l) => l['recording']), [name, name]);
  });

  test('clear deletes everything', () async {
    final h = await open();
    h.controller.settings.keepSound = true;
    await say(h, [TranslatedSegment(speaker: 'NEW1', khmer: '', english: 'One')], _t1);
    await h.controller.saveNow();
    await settle();
    expect(wavs(), hasLength(1));

    h.controller.clearConversation();
    await settle();
    expect(wavs(), isEmpty);
    expect(File('${recDir.path}${Platform.pathSeparator}lines.json').existsSync(), isFalse);
  });

  test('a clip that arrives while saving is not swept away', () async {
    final h = await open();
    h.controller.settings.keepSound = true;
    await say(h, [TranslatedSegment(speaker: 'NEW1', khmer: '', english: 'One')], _t1);
    final saving = h.controller.saveNow();
    await say(h, [TranslatedSegment(speaker: 'NEW2', khmer: '', english: 'Two')], _t2, seed: 53);
    await saving;
    await settle();
    expect(wavs(), hasLength(2));
  });

  test('clearing while saving leaves nothing', () async {
    final h = await open();
    h.controller.settings.keepSound = true;
    await say(h, [TranslatedSegment(speaker: 'NEW1', khmer: '', english: 'One')], _t1);
    final saving = h.controller.saveNow();
    h.controller.clearConversation();
    await saving;
    await settle();
    await store.delete();
    expect(recDir.listSync(), isEmpty);
    expect(await store.read(), isNull);
  });

  test('deleting a line and saveNow removes its WAV and keeps others', () async {
    final h = await open();
    h.controller.settings.keepSound = true;
    await say(h, [TranslatedSegment(speaker: 'NEW1', khmer: '', english: 'One')], _t1);
    await say(h, [TranslatedSegment(speaker: 'NEW2', khmer: '', english: 'Two')], _t2, seed: 53);
    await h.controller.saveNow();
    await settle();
    expect(wavs(), hasLength(2));

    h.controller.deleteUtterance(h.controller.utterances.first.id);
    await h.controller.saveNow();
    await settle();

    final kept = RecordingStore.nameFor(_t2);
    expect(wavs().map((f) => f.path.split(Platform.pathSeparator).last), [kept]);
    final lines = linesJson();
    expect(lines.map((l) => l['english']), ['Two']);
  });

  test('reopening keeps recordings of restored lines', () async {
    final h1 = await open();
    h1.controller.settings.keepSound = true;
    await say(h1, [TranslatedSegment(speaker: 'NEW1', khmer: '', english: 'One')], _t1);
    await h1.controller.saveNow();
    await settle();
    harnesses.remove(h1);
    h1.controller.dispose();

    final h2 = await open();
    expect(h2.controller.utterances, hasLength(1));
    final name = RecordingStore.nameFor(_t1);
    expect(h2.controller.utterances.single.recording, name);
    expect(File('${recDir.path}${Platform.pathSeparator}$name').existsSync(), isTrue);
  });

  test('turning the switch off keeps old clips but adds no new ones', () async {
    final h = await open();
    h.controller.settings.keepSound = true;
    await say(h, [TranslatedSegment(speaker: 'NEW1', khmer: '', english: 'One')], _t1);
    h.controller.settings.keepSound = false;
    await say(h, [TranslatedSegment(speaker: 'NEW2', khmer: '', english: 'Two')], _t2, seed: 53);
    await h.controller.saveNow();
    await settle();

    expect(wavs(), hasLength(1));
    expect(wavs().single.path.split(Platform.pathSeparator).last, RecordingStore.nameFor(_t1));
    expect(h.controller.utterances[1].recording, isNull);
  });

  testWidgets('the status text shows it only when on', (tester) async {
    // No conversation store: no save timer to leave pending.
    final h = Harness(family: FamilyStore.inMemory(), recordings: recordings);
    harnesses.add(h);
    await h.controller.init();
    await h.controller.start();
    expect(h.controller.statusText, isNot(contains('keeping the sound')));
    h.controller.settings.keepSound = true;
    expect(h.controller.statusText, endsWith(' · keeping the sound'));
    h.controller.settings.keepSound = false;
    expect(h.controller.statusText, isNot(contains('keeping the sound')));
    await h.controller.stop();
  });
}
