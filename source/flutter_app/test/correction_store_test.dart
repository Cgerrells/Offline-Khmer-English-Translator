import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/storage/correction_store.dart';

void main() {
  late Directory dir;
  late Directory clips;
  late File file;
  late CorrectionStore store;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('correction_store_test');
    file = File('${dir.path}${Platform.pathSeparator}corrections.json');
    clips = Directory('${dir.path}${Platform.pathSeparator}fix_clips');
    store = CorrectionStore(file: file, clips: clips);
  });

  tearDown(() async {
    await store.flush();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  // "sua sdei" (hello) in Khmer.
  const hello = '\u179F\u17BD\u17B8\u178F\u17B8';

  test('same sentence found with other spaces, zero-width space and full stop', () {
    store.remember(said: hello, meaning: 'hello', fromEnglish: false);
    expect(store.meaningOf('$hello\u200B.', fromEnglish: false), 'hello');
    expect(store.meaningOf('  $hello  ', fromEnglish: false), 'hello');
  });

  test('"I will go" does not find "I will not go"', () {
    store.remember(said: 'I will go', meaning: 'ok', fromEnglish: true);
    expect(store.meaningOf('I will not go', fromEnglish: true), isNull);
  });

  test('"5.5" and "55" differ', () {
    store.remember(said: '5.5', meaning: 'five point five', fromEnglish: true);
    expect(store.meaningOf('5.5', fromEnglish: true), 'five point five');
    expect(store.meaningOf('55', fromEnglish: true), isNull);
  });

  test('"we\'re" and "were" differ', () {
    store.remember(said: "we're", meaning: 'we are', fromEnglish: true);
    expect(store.meaningOf("we're", fromEnglish: true), 'we are');
    expect(store.meaningOf('were', fromEnglish: true), isNull);
  });

  test('"You are going?" and "You are going." differ', () {
    store.remember(said: 'You are going?', meaning: 'question', fromEnglish: true);
    expect(store.meaningOf('You are going?', fromEnglish: true), 'question');
    expect(store.meaningOf('You are going.', fromEnglish: true), isNull);
  });

  test('a fix of English is not used for Khmer with the same letters', () {
    store.remember(said: 'OK', meaning: hello, fromEnglish: true);
    expect(store.meaningOf('ok', fromEnglish: true), hello);
    expect(store.meaningOf('OK', fromEnglish: false), isNull);
  });

  test('the newest wins and undoRemember brings the old one back', () {
    final first = store.remember(said: 'I will go', meaning: 'old', fromEnglish: true)!;
    final second = store.remember(said: 'I will go', meaning: 'new', fromEnglish: true)!;
    expect(store.meaningOf('I will go', fromEnglish: true), 'new');
    expect(store.all.first.id, second.added.id);
    expect(first.replaced, isNull);
    store.undoRemember(second);
    expect(store.meaningOf('I will go', fromEnglish: true), 'old');
    expect(store.all.length, 1);
  });

  test('delete removes the fix', () {
    final change = store.remember(said: 'I will go', meaning: 'ok', fromEnglish: true)!;
    store.delete(change.added.id);
    expect(store.meaningOf('I will go', fromEnglish: true), isNull);
    expect(store.all, isEmpty);
  });

  test('changeMeaning changes the meaning, a blank one does nothing', () {
    final change = store.remember(said: 'I will go', meaning: 'ok', fromEnglish: true)!;
    store.changeMeaning(change.added.id, '  yes I will  ');
    expect(store.meaningOf('I will go', fromEnglish: true), 'yes I will');
    store.changeMeaning(change.added.id, '   ');
    expect(store.meaningOf('I will go', fromEnglish: true), 'yes I will');
  });

  test('only the newest 2,000 fixes are kept', () {
    for (var i = 0; i <= CorrectionStore.maxFixes; i++) {
      store.remember(said: 'sentence $i', meaning: 'm$i', fromEnglish: true);
    }
    expect(store.all.length, CorrectionStore.maxFixes);
    expect(store.meaningOf('sentence 0', fromEnglish: true), isNull);
    expect(store.meaningOf('sentence ${CorrectionStore.maxFixes}', fromEnglish: true),
        'm${CorrectionStore.maxFixes}');
  });

  test('a new store on the same file keeps ids going up and timesUsed', () async {
    final change = store.remember(said: 'I will go', meaning: 'ok', fromEnglish: true)!;
    store.countUse('I will go', fromEnglish: true);
    await store.flush();

    final reopened = CorrectionStore(file: file, clips: clips);
    await reopened.load();
    expect(reopened.meaningOf('I will go', fromEnglish: true), 'ok');
    expect(reopened.all.single.timesUsed, 1);

    final next = reopened.remember(said: 'I will stay', meaning: 'ok', fromEnglish: true)!;
    expect(next.added.id, greaterThan(change.added.id));
    await reopened.flush();
  });

  test('a broken file is moved aside and the store works', () async {
    await file.writeAsString('not json at all {');
    await store.load();
    final bad = File('${dir.path}${Platform.pathSeparator}corrections.bad.json');
    expect(bad.existsSync(), isTrue);
    expect(file.existsSync(), isFalse);

    store.remember(said: 'I will go', meaning: 'ok', fromEnglish: true);
    await store.flush();
    expect(file.existsSync(), isTrue);
  });

  test('one broken fix is skipped and the rest are kept', () async {
    await file.writeAsString('''
{"version":1,"nextId":3,"fixes":[
 {"id":1,"said":"I will go","meaning":"ok","fromEnglish":true,"date":"2026-01-01T00:00:00.000Z"},
 {"id":2,"said":"broken","meaning":5,"fromEnglish":true,"date":"2026-01-01T00:00:00.000Z"}]}
''');
    await store.load();
    expect(store.all.length, 1);
    expect(store.meaningOf('I will go', fromEnglish: true), 'ok');
    expect(store.meaningOf('broken', fromEnglish: true), isNull);
  });

  test('keepClip writes the file, delete and forgetAll remove it', () async {
    final change = store.remember(said: 'I will go', meaning: 'ok', fromEnglish: true)!;
    await store.keepClip(change.added.id, Uint8List.fromList([1, 2, 3]));
    final clipFile = File('${clips.path}${Platform.pathSeparator}${change.added.id}.wav');
    expect(clipFile.existsSync(), isTrue);
    expect(store.all.single.clip, '${change.added.id}.wav');

    store.delete(change.added.id);
    await store.flush();
    expect(clipFile.existsSync(), isFalse);

    final change2 = store.remember(said: 'I will stay', meaning: 'ok', fromEnglish: true)!;
    await store.keepClip(change2.added.id, Uint8List.fromList([4, 5]));
    await store.forgetAll();
    expect(clipFile.existsSync(), isFalse);
    expect(File('${clips.path}${Platform.pathSeparator}${change2.added.id}.wav').existsSync(), isFalse);
  });

  test('forgetAll leaves no text on disk', () async {
    store.remember(said: 'I will go', meaning: 'ok', fromEnglish: true);
    await store.flush();
    expect(file.existsSync(), isTrue);
    await store.forgetAll();
    expect(file.existsSync(), isFalse);
    expect(File('${file.path}.tmp').existsSync(), isFalse);
  });

  test('forgetAll right after keepClip (not awaited) leaves no clip', () async {
    final change = store.remember(said: 'I will go', meaning: 'ok', fromEnglish: true)!;
    final kept = store.keepClip(change.added.id, Uint8List.fromList([1, 2, 3]));
    final forgot = store.forgetAll();
    await kept;
    await forgot;
    expect(File('${clips.path}${Platform.pathSeparator}${change.added.id}.wav').existsSync(), isFalse);
    expect(file.existsSync(), isFalse);
  });

  test('restore after delete brings the fix back without a clip', () async {
    final change = store.remember(said: 'I will go', meaning: 'ok', fromEnglish: true)!;
    await store.keepClip(change.added.id, Uint8List.fromList([1]));
    final removed = store.all.single;
    store.delete(removed.id);
    await store.flush();
    store.restore(removed);
    expect(store.meaningOf('I will go', fromEnglish: true), 'ok');
    expect(store.all.single.clip, isNull);
  });

  test('restore does nothing when the sentence was fixed again', () async {
    final change = store.remember(said: 'I will go', meaning: 'ok', fromEnglish: true)!;
    final removed = store.all.single;
    store.delete(removed.id);
    store.remember(said: 'I will go', meaning: 'new meaning', fromEnglish: true);
    store.restore(removed);
    expect(store.all.length, 1);
    expect(store.meaningOf('I will go', fromEnglish: true), 'new meaning');
    expect(change.added.id, isNotNull);
  });

  test('"Are you going ?" finds "are you going?"', () {
    store.remember(said: 'are you going?', meaning: 'question', fromEnglish: true);
    expect(store.meaningOf('Are you going ?', fromEnglish: true), 'question');
  });

  test('100 meaningOf calls over 2,000 fixes take under a second', () {
    final memory = CorrectionStore.inMemory();
    for (var i = 0; i < 2000; i++) {
      memory.remember(said: 'sentence $i', meaning: 'm$i', fromEnglish: true);
    }
    final watch = Stopwatch()..start();
    for (var i = 0; i < 100; i++) {
      memory.meaningOf('sentence ${i % 2000}', fromEnglish: true);
    }
    watch.stop();
    expect(watch.elapsedMilliseconds, lessThan(1000));
  });
}
