import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/storage/conversation_store.dart';
import 'package:khmer_translator/storage/recording_store.dart';

void main() {
  late Directory dir;
  late RecordingStore store;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('recording_store_test');
    store = RecordingStore(directory: dir);
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Uint8List bytes(String s) => Uint8List.fromList(s.codeUnits);

  final speakerA = SavedSpeaker(
    id: 'S1',
    name: 'Dara',
    colorIndex: 0,
    voiceIndex: 0,
    lastHeard: DateTime(2026),
  );
  final speakerB = SavedSpeaker(
    id: 'S2',
    name: 'Sokha',
    colorIndex: 1,
    voiceIndex: 1,
    lastHeard: DateTime(2026),
  );

  SavedLine line(String khmer, {String? recording}) => SavedLine(
        speakerId: 'S1',
        khmer: khmer,
        english: khmer,
        time: DateTime(2026, 5, 1, 10, 30, 45, 500),
        recording: recording,
      );

  SavedConversation conversation({required List<SavedLine> lines}) => SavedConversation(
        speakers: [speakerA, speakerB],
        lines: lines,
        nextSpeakerNumber: 3,
      );

  File linesFile() => File('${dir.path}${Platform.pathSeparator}lines.json');

  test('nameFor formats the local start time', () {
    expect(
      RecordingStore.nameFor(DateTime(2026, 5, 1, 9, 8, 7, 42)),
      '20260501-090807-042.wav',
    );
  });

  test('add writes the exact bytes', () async {
    final wav = bytes('RIFF....WAVEdata');
    await store.add('clip.wav', wav);
    final file = File('${dir.path}${Platform.pathSeparator}clip.wav');
    expect(file.existsSync(), isTrue);
    expect(file.readAsBytesSync(), wav);
  });

  test('add over maxBytes is skipped', () async {
    final small = RecordingStore(directory: dir, maxBytes: 10);
    await small.add('big.wav', bytes('0123456789')); // exactly 10 bytes: kept
    await small.add('more.wav', bytes('x')); // would be 11: skipped
    expect(File('${dir.path}${Platform.pathSeparator}big.wav').existsSync(), isTrue);
    expect(File('${dir.path}${Platform.pathSeparator}more.wav').existsSync(), isFalse);
  });

  test('sync writes only recorded lines and keeps unused wavs without sweep', () async {
    await store.add('a.wav', bytes('aaa'));
    await store.add('b.wav', bytes('bbb'));
    await store.add('c.wav', bytes('ccc'));

    await store.sync(conversation(lines: [
      line('hello', recording: 'a.wav'),
      line('no sound'),
    ]));

    final json = linesFile().readAsStringSync();
    expect(json.contains('a.wav'), isTrue);
    expect(json.contains('hello'), isTrue);
    expect(json.contains('no sound'), isFalse);
    // Only speaker S1 is kept (the speaker of the recorded line).
    expect(json.contains('Dara'), isTrue);
    expect(json.contains('Sokha'), isFalse);
    // Unused wavs stay without sweep.
    expect(File('${dir.path}${Platform.pathSeparator}b.wav').existsSync(), isTrue);
    expect(File('${dir.path}${Platform.pathSeparator}c.wav').existsSync(), isTrue);
  });

  test('sweep deletes only unused wavs and leaves a foreign file alone', () async {
    await store.add('a.wav', bytes('aaa'));
    await store.add('b.wav', bytes('bbb'));
    File('${dir.path}${Platform.pathSeparator}notes.txt').writeAsStringSync('mine');

    await store.sync(
      conversation(lines: [line('hello', recording: 'a.wav')]),
      sweep: true,
    );

    expect(File('${dir.path}${Platform.pathSeparator}a.wav').existsSync(), isTrue);
    expect(File('${dir.path}${Platform.pathSeparator}b.wav').existsSync(), isFalse);
    expect(File('${dir.path}${Platform.pathSeparator}notes.txt').existsSync(), isTrue);
  });

  test('sync with no recorded lines deletes lines.json', () async {
    await store.add('a.wav', bytes('aaa'));
    await store.sync(conversation(lines: [line('hello', recording: 'a.wav')]));
    expect(linesFile().existsSync(), isTrue);
    await store.sync(conversation(lines: [line('no sound')]));
    expect(linesFile().existsSync(), isFalse);
  });

  test('same lines.json text is not rewritten', () async {
    await store.add('a.wav', bytes('aaa'));
    final c = conversation(lines: [line('hello', recording: 'a.wav')]);
    await store.sync(c);
    final firstModified = linesFile().lastModifiedSync();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await store.sync(c);
    expect(linesFile().lastModifiedSync(), firstModified);
  });

  test('deleteAll removes every recording and lines.json', () async {
    await store.add('a.wav', bytes('aaa'));
    await store.add('b.wav', bytes('bbb'));
    await store.sync(conversation(lines: [line('hello', recording: 'a.wav')]));
    expect(linesFile().existsSync(), isTrue);

    await store.deleteAll();
    expect(linesFile().existsSync(), isFalse);
    expect(File('${dir.path}${Platform.pathSeparator}a.wav').existsSync(), isFalse);
    expect(File('${dir.path}${Platform.pathSeparator}b.wav').existsSync(), isFalse);
  });

  test('missing folder is not created by sync or deleteAll', () async {
    final missing = Directory('${dir.path}${Platform.pathSeparator}gone');
    final fresh = RecordingStore(directory: missing);
    await fresh.sync(conversation(lines: [line('hello', recording: 'a.wav')]));
    expect(missing.existsSync(), isFalse);
    await fresh.deleteAll();
    expect(missing.existsSync(), isFalse);
  });

  test('bad names are ignored', () async {
    await store.add('bad/name.wav', bytes('x'));
    await store.add('bad\\name.wav', bytes('x'));
    await store.add('../escape.wav', bytes('x'));
    expect(dir.listSync(), isEmpty);
  });

  test('calls run in order: add then deleteAll without awaiting leaves nothing', () async {
    final first = store.add('a.wav', bytes('aaa'));
    final second = store.deleteAll();
    await first;
    await second;
    expect(dir.listSync(), isEmpty);
  });
}