import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/storage/conversation_store.dart';

void main() {
  late Directory dir;
  late ConversationStore store;
  late File file;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('conversation_store_test');
    file = File('${dir.path}${Platform.pathSeparator}conversation.json');
    store = ConversationStore(file: file);
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  final speaker = SavedSpeaker(
    id: 'S1',
    name: 'Speaker 1',
    colorIndex: 0,
    voiceIndex: 0,
    lastHeard: DateTime(2026),
  );

  SavedLine line(String khmer, {bool fromEnglish = false}) => SavedLine(
        speakerId: 'S1',
        khmer: khmer,
        english: khmer,
        time: DateTime(2026, 5, 1, 10, 30, 45, 500),
        fromEnglish: fromEnglish,
      );

  test('round trip keeps Khmer text, fromEnglish, person id and times', () async {
    final time = DateTime(2026, 5, 1, 10, 30, 45, 500);
    final heard = DateTime(2026, 5, 1, 8, 0);
    final c = SavedConversation(
      speakers: [
        SavedSpeaker(
          id: 'S1',
          name: 'Dara',
          colorIndex: 3,
          voiceIndex: 5,
          personId: 'p1',
          lastHeard: heard,
        ),
      ],
      lines: [
        SavedLine(
          speakerId: 'S1',
          khmer: 'សួស្តី តើសប្បាយរីករាយដែរទេ?',
          english: 'Hello, how are you?',
          time: time,
          fromEnglish: true,
        ),
      ],
      nextSpeakerNumber: 2,
    );

    await store.write(c);
    final read = await store.read();
    expect(read, isNotNull);
    expect(read!.lines, hasLength(1));
    expect(read.lines.first.khmer, 'សួស្តី តើសប្បាយរីករាយដែរទេ?');
    expect(read.lines.first.english, 'Hello, how are you?');
    expect(read.lines.first.fromEnglish, isTrue);
    expect(read.lines.first.time, time);
    expect(read.speakers.single.personId, 'p1');
    expect(read.speakers.single.name, 'Dara');
    expect(read.speakers.single.lastHeard, heard);
    expect(read.nextSpeakerNumber, 2);
    expect(read.isEmpty, isFalse);
  });

  test('round trip keeps the recording file name', () async {
    final c = SavedConversation(
      speakers: [speaker],
      lines: [
        SavedLine(
          speakerId: 'S1',
          khmer: 'សួស្តី',
          english: 'Hello',
          time: DateTime(2026, 5, 1, 10, 30, 45, 500),
          recording: '20260501-103045-500.wav',
        ),
        line('no sound'),
      ],
      nextSpeakerNumber: 2,
    );
    await store.write(c);
    final read = await store.read();
    expect(read!.lines.first.recording, '20260501-103045-500.wav');
    expect(read.lines.last.recording, isNull);
  });

  test('a missing or non-string recording reads as null and the line is kept', () async {
    await file.writeAsString('''
{
  "version": 1,
  "nextSpeakerNumber": 2,
  "speakers": [
    {"id": "S1", "name": "Speaker 1", "colorIndex": 0, "voiceIndex": 0, "lastHeard": "2026-05-01T08:00:00.000Z"}
  ],
  "lines": [
    {"speakerId": "S1", "khmer": "a", "english": "a", "time": "2026-05-01T08:00:00.000Z"},
    {"speakerId": "S1", "khmer": "b", "english": "b", "time": "2026-05-01T08:00:00.000Z", "recording": 42}
  ]
}''');
    final read = await store.read();
    expect(read, isNotNull);
    expect(read!.lines.map((l) => l.khmer), ['a', 'b']);
    expect(read.lines.every((l) => l.recording == null), isTrue);
  });

  test('missing file reads as null', () async {
    expect(await store.read(), isNull);
    expect(file.existsSync(), isFalse);
  });

  test('broken JSON reads as null and is renamed to conversation.bad.json', () async {
    await file.writeAsString('{not json');
    expect(await store.read(), isNull);
    expect(file.existsSync(), isFalse);
    final bad = File('${dir.path}${Platform.pathSeparator}conversation.bad.json');
    expect(bad.existsSync(), isTrue);
    expect(bad.readAsStringSync(), '{not json');

    // A newer broken file replaces the older bad one.
    await file.writeAsString('{"version": 2}');
    expect(await store.read(), isNull);
    expect(bad.readAsStringSync(), '{"version": 2}');
  });

  test('one bad line or speaker is skipped, the rest kept; orphan lines skipped', () async {
    await file.writeAsString('''
{
  "version": 1,
  "nextSpeakerNumber": 3,
  "speakers": [
    {"id": "S1", "name": "Speaker 1", "colorIndex": 0, "voiceIndex": 0, "lastHeard": "2026-05-01T08:00:00.000Z"},
    {"id": "S2", "name": 42, "colorIndex": 1, "voiceIndex": 1, "lastHeard": "2026-05-01T08:00:00.000Z"}
  ],
  "lines": [
    {"speakerId": "S1", "khmer": "good", "english": "good", "time": "2026-05-01T08:00:00.000Z"},
    {"speakerId": "S1", "khmer": 7, "english": "bad", "time": "2026-05-01T08:00:00.000Z"},
    {"speakerId": "S9", "khmer": "orphan", "english": "orphan", "time": "2026-05-01T08:00:00.000Z"}
  ]
}''');
    final read = await store.read();
    expect(read, isNotNull);
    expect(read!.speakers.map((s) => s.id), ['S1']); // S2 broken: skipped
    expect(read.lines.map((l) => l.khmer), ['good']); // bad type and orphan speaker skipped
    expect(read.nextSpeakerNumber, 3);
  });

  test('write keeps only the newest 2000 lines', () async {
    final c = SavedConversation(
      speakers: [speaker],
      lines: [
        for (var i = 0; i < 2500; i++)
          SavedLine(
            speakerId: 'S1',
            khmer: 'line $i',
            english: 'line $i',
            time: DateTime(2026, 5, 1).add(Duration(minutes: i)),
          ),
      ],
      nextSpeakerNumber: 2,
    );
    await store.write(c);
    final read = await store.read();
    expect(read!.lines, hasLength(ConversationStore.maxLines));
    expect(read.lines.first.khmer, 'line 500');
    expect(read.lines.last.khmer, 'line 2499');
  });

  test('writing an empty conversation deletes the file', () async {
    await store.write(SavedConversation(
      speakers: [speaker],
      lines: [line('សួស្តី')],
      nextSpeakerNumber: 2,
    ));
    expect(file.existsSync(), isTrue);
    await store.write(const SavedConversation(speakers: [], lines: [], nextSpeakerNumber: 1));
    expect(file.existsSync(), isFalse);
    expect(await store.read(), isNull);
  });

  test('two quick writes run in order and leave the last one', () async {
    final first = SavedConversation(
      speakers: [speaker],
      lines: [line('first')],
      nextSpeakerNumber: 2,
    );
    final second = SavedConversation(
      speakers: [speaker],
      lines: [line('second')],
      nextSpeakerNumber: 2,
    );
    await store.write(first);
    await store.write(second);
    final read = await store.read();
    expect(read!.lines.single.khmer, 'second');
  });

  test('same text is not written twice', () async {
    final c = SavedConversation(
      speakers: [speaker],
      lines: [line('សួស្តី'), line('ធា្លក់ណា?')],
      nextSpeakerNumber: 2,
    );
    await store.write(c);
    final firstModified = file.lastModifiedSync();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await store.write(c);
    expect(file.lastModifiedSync(), firstModified); // unchanged: skipped

    // If the file is gone, the same text is written again.
    file.deleteSync();
    await store.write(c);
    expect(file.existsSync(), isTrue);
    final read = await store.read();
    expect(read!.lines, hasLength(2));
  });

  test('delete removes the file, the tmp and a broken file kept aside', () async {
    await store.write(SavedConversation(
      speakers: [speaker],
      lines: [line('សួស្តី')],
      nextSpeakerNumber: 2,
    ));
    File('${file.path}.tmp').writeAsStringSync('leftover');
    final bad = File('${dir.path}${Platform.pathSeparator}conversation.bad.json')
      ..writeAsStringSync('broken');
    await store.delete();
    expect(bad.existsSync(), isFalse);
    expect(file.existsSync(), isFalse);
    expect(File('${file.path}.tmp').existsSync(), isFalse);
    expect(await store.read(), isNull);
  });
}
