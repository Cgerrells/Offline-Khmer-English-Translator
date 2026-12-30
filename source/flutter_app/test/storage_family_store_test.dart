import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:khmer_translator/storage/family_store.dart';

Int16List _sample(int n) => Int16List.fromList(List.generate(n, (i) => (i * 7) % 30000 - 15000));

String _pcmOf(Int16List s) {
  final data = ByteData(s.length * 2);
  for (var i = 0; i < s.length; i++) {
    data.setInt16(i * 2, s[i], Endian.little);
  }
  return base64Encode(data.buffer.asUint8List());
}

String _restoreJson({
  List<Map<String, Object?>> people = const [],
  Map<String, Object?>? me,
  String format = 'khmer-translator-people',
  Object version = 1,
}) =>
    jsonEncode({'format': format, 'version': version, 'people': people, 'me': me});

Map<String, Object?> _entry(String id, String name, int voiceIndex, Int16List sample,
    {DateTime? lastHeard}) =>
    {
      'id': id,
      'name': name,
      'voiceIndex': voiceIndex,
      'lastHeard': (lastHeard ?? DateTime(2030, 1, 2)).toIso8601String(),
      'pcm': _pcmOf(sample),
    };

void main() {
  late Directory dir;
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    dir = Directory.systemTemp.createTempSync('family_store_test');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  FamilyStore make() => FamilyStore(prefs: prefs, directory: () async => dir);

  Future<FamilyStore> reload() async {
    final s = make();
    await s.init();
    return s;
  }

  test('add then reload round-trips', () async {
    final store = make();
    await store.init();
    final sample = _sample(32000);
    await store.add(name: 'Mom', sample: sample, voiceIndex: 2);

    final again = await reload();
    expect(again.people.single.name, 'Mom');
    expect(again.people.single.voiceIndex, 2);
    expect(again.people.single.sample.length, 32000);
    expect(again.people.single.sample[5], sample[5]);
  });

  test('people sorted by lastHeard desc', () async {
    final store = make();
    await store.init();
    final a = await store.add(name: 'A', sample: _sample(10), voiceIndex: 0);
    await Future<void>.delayed(const Duration(milliseconds: 2));
    final b = await store.add(name: 'B', sample: _sample(10), voiceIndex: 1);
    await store.touch(b.id, DateTime(2030));
    expect(store.people.map((p) => p.id), [b.id, a.id]);
    await store.touch(a.id, DateTime(2031));
    expect(store.people.map((p) => p.id), [a.id, b.id]);
    expect((await reload()).people.map((p) => p.id), [a.id, b.id]);
  });

  test('rename, updateSample, delete, forgetAll persist', () async {
    final store = make();
    await store.init();
    final a = await store.add(name: 'A', sample: _sample(10), voiceIndex: 0);
    await Future<void>.delayed(const Duration(milliseconds: 2));
    final b = await store.add(name: 'B', sample: _sample(10), voiceIndex: 1);

    await store.rename(a.id, 'Aunt');
    final newSample = _sample(20);
    await store.updateSample(a.id, newSample);
    var again = await reload();
    expect(again.person(a.id)!.name, 'Aunt');
    expect(again.person(a.id)!.sample.length, 20);

    await store.delete(b.id);
    expect(File('${dir.path}/${b.id}.pcm').existsSync(), isFalse);
    again = await reload();
    expect(again.people.map((p) => p.id), [a.id]);

    await store.forgetAll();
    expect(store.people, isEmpty);
    expect(dir.listSync().where((f) => f.path.endsWith('.pcm')), isEmpty);
    expect((await reload()).people, isEmpty);
  });

  test('corrupt data is skipped', () async {
    SharedPreferences.setMockInitialValues({'familyPeople': 'not json'});
    prefs = await SharedPreferences.getInstance();
    final bad = await reload();
    expect(bad.people, isEmpty);

    final store = make();
    await store.init();
    final a = await store.add(name: 'A', sample: _sample(10), voiceIndex: 0);
    await Future<void>.delayed(const Duration(milliseconds: 2));
    final b = await store.add(name: 'B', sample: _sample(10), voiceIndex: 1);
    File('${dir.path}/${a.id}.pcm').deleteSync();
    final again = await reload();
    expect(again.people.map((p) => p.id), [b.id]);
  });

  test('a failed load never overwrites what is stored', () async {
    final good = make();
    await good.init();
    final mom = await good.add(name: 'Mom', sample: _sample(100), voiceIndex: 1);
    await good.setMe(_sample(200));

    // The voices folder can't be opened this time.
    final broken = FamilyStore(prefs: prefs, directory: () async => throw const FileSystemException('no access'));
    await broken.init();
    expect(broken.people, isEmpty);
    // The session still works in memory…
    final temp = await broken.add(name: 'Visitor', sample: _sample(50), voiceIndex: 0);
    expect(broken.person(temp.id)!.name, 'Visitor');
    await broken.setMe(_sample(10));
    await broken.forgetAll();
    expect(broken.people, isEmpty);

    // …but nothing it did reached storage.
    final again = await reload();
    expect(again.people.map((p) => p.id), [mom.id]);
    expect(again.people.single.sample.length, 100);
    expect(again.me!.sample.length, 200);
  });

  test('entries skipped at load are written back, not dropped', () async {
    final store = make();
    await store.init();
    final a = await store.add(name: 'A', sample: _sample(10), voiceIndex: 0);
    await Future<void>.delayed(const Duration(milliseconds: 2));
    final b = await store.add(name: 'B', sample: _sample(10), voiceIndex: 1);

    // A's sample is unreadable for a while (e.g. storage not mounted yet).
    final aFile = File('${dir.path}/${a.id}.pcm');
    final aBytes = aFile.readAsBytesSync();
    aFile.deleteSync();
    final partial = await reload();
    expect(partial.people.map((p) => p.id), [b.id]);
    await partial.add(name: 'C', sample: _sample(10), voiceIndex: 2);
    await partial.rename(b.id, 'Bee');

    // A comes back once its file is readable again.
    aFile.writeAsBytesSync(aBytes);
    final again = await reload();
    expect(again.people.map((p) => p.name).toSet(), {'A', 'Bee', 'C'});
    expect(again.person(a.id)!.name, 'A');
  });

  test('a sample write goes through a temporary file', () async {
    final store = make();
    await store.init();
    final p = await store.add(name: 'Mom', sample: _sample(10), voiceIndex: 0);
    expect(dir.listSync().where((f) => f.path.endsWith('.tmp')), isEmpty);

    // The temporary file can't be written: the saved sample stays whole and untouched.
    Directory('${dir.path}/${p.id}.pcm.tmp').createSync();
    await store.updateSample(p.id, _sample(40));
    expect(File('${dir.path}/${p.id}.pcm').lengthSync(), 20);
    Directory('${dir.path}/${p.id}.pcm.tmp').deleteSync();

    await store.updateSample(p.id, _sample(40));
    expect(File('${dir.path}/${p.id}.pcm').lengthSync(), 80);
    expect(dir.listSync().where((f) => f.path.endsWith('.tmp')), isEmpty);
    expect((await reload()).person(p.id)!.sample.length, 40);
  });

  test('inMemory works without files', () async {
    final store = FamilyStore.inMemory();
    await store.init();
    final p = await store.add(name: 'Mom', sample: _sample(10), voiceIndex: 0);
    expect(store.person(p.id)!.name, 'Mom');
    await store.rename(p.id, 'Mother');
    expect(store.people.single.name, 'Mother');
    await store.delete(p.id);
    expect(store.people, isEmpty);
  });

  test('people added in the same clock tick get distinct ids', () async {
    final s = make();
    await s.init();
    final ids = <String>{};
    for (var i = 0; i < 20; i++) {
      ids.add((await s.add(name: 'P$i', sample: _sample(10), voiceIndex: 0)).id);
    }
    expect(ids.length, 20);
  });

  test('Me voice is kept apart from people and persists', () async {
    final store = make();
    await store.init();
    final mom = await store.add(name: 'Mom', sample: _sample(10), voiceIndex: 1);
    await store.setMe(_sample(48000));
    expect(store.me!.id, FamilyStore.meId);
    expect(store.me!.name, 'Me');
    expect(store.people.map((p) => p.id), [mom.id]);
    expect(store.person(FamilyStore.meId), isNull);

    var again = await reload();
    expect(again.me!.sample.length, 48000);
    expect(again.people.map((p) => p.id), [mom.id]);

    // Forgetting the family leaves the user's own voice alone.
    await again.forgetAll();
    expect(again.me, isNotNull);

    await again.removeMe();
    expect(again.me, isNull);
    expect(File('${dir.path}/${FamilyStore.meId}.pcm').existsSync(), isFalse);
    again = await reload();
    expect(again.me, isNull);
  });

  group('backup', () {
    late Directory backupDir;

    setUp(() {
      backupDir = Directory.systemTemp.createTempSync('family_backup_test');
    });

    tearDown(() {
      if (backupDir.existsSync()) backupDir.deleteSync(recursive: true);
    });

    FamilyStore makeBackup() =>
        FamilyStore(prefs: prefs, directory: () async => dir, backupDirectory: () async => backupDir);

    Future<FamilyStore> reloadBackup() async {
      final s = makeBackup();
      await s.init();
      return s;
    }

    File backupFile() => File('${backupDir.path}/people-backup.json');

    Map<String, Object?> readBackup() => jsonDecode(backupFile().readAsStringSync()) as Map<String, Object?>;

    test('round trip: backup of one store restores into a fresh one', () async {
      final store = makeBackup();
      await store.init();
      final momSample = _sample(32000);
      final dadSample = _sample(500);
      final mom = await store.add(name: 'Mom', sample: momSample, voiceIndex: 2);
      await Future<void>.delayed(const Duration(milliseconds: 2));
      final dad = await store.add(name: 'Dad', sample: dadSample, voiceIndex: 1);
      await store.setMe(_sample(700));
      await store.backupDone;

      final data = readBackup();
      expect(data['format'], 'khmer-translator-people');
      expect(data['version'], 1);
      expect((data['people'] as List).length, 2);
      expect(data['me'], isNotNull);

      // Restore into a fresh store with empty storage.
      SharedPreferences.setMockInitialValues({});
      final freshPrefs = await SharedPreferences.getInstance();
      final freshDir = Directory.systemTemp.createTempSync('family_restore_test');
      try {
        final restoreDir = Directory.systemTemp.createTempSync('family_restore_backup');
        try {
          backupFile().copySync('${restoreDir.path}/people-restore.json');
          final fresh = FamilyStore(
            prefs: freshPrefs,
            directory: () async => freshDir,
            backupDirectory: () async => restoreDir,
          );
          await fresh.init();
          await fresh.backupDone;

          expect(fresh.people.length, 2);
          final m = fresh.person(mom.id)!;
          expect(m.name, 'Mom');
          expect(m.voiceIndex, 2);
          expect(m.sample.length, momSample.length);
          expect(m.sample[5], momSample[5]);
          expect(m.sample[momSample.length - 1], momSample[momSample.length - 1]);
          final d = fresh.person(dad.id)!;
          expect(d.name, 'Dad');
          expect(d.voiceIndex, 1);
          expect(d.sample.length, dadSample.length);
          expect(fresh.me, isNotNull);
          expect(fresh.me!.sample.length, 700);
          expect(fresh.me!.name, 'Me');
          // The restore file was consumed.
          expect(File('${restoreDir.path}/people-restore.json').existsSync(), isFalse);
        } finally {
          if (restoreDir.existsSync()) restoreDir.deleteSync(recursive: true);
        }
      } finally {
        if (freshDir.existsSync()) freshDir.deleteSync(recursive: true);
      }
    });

    test('rename, delete and forgetAll are reflected in the backup', () async {
      final store = makeBackup();
      await store.init();
      final a = await store.add(name: 'A', sample: _sample(10), voiceIndex: 0);
      await Future<void>.delayed(const Duration(milliseconds: 2));
      final b = await store.add(name: 'B', sample: _sample(10), voiceIndex: 1);
      await store.backupDone;
      expect((readBackup()['people'] as List).length, 2);

      await store.rename(a.id, 'Aunt');
      await store.backupDone;
      var people = readBackup()['people'] as List;
      expect(people.where((e) => (e as Map)['id'] == a.id).single['name'], 'Aunt');

      await store.delete(b.id);
      await store.backupDone;
      people = readBackup()['people'] as List;
      expect(people.length, 1);
      expect((people.single as Map)['id'], a.id);

      await store.forgetAll();
      await store.backupDone;
      expect(backupFile().existsSync(), isFalse);
    });

    test('backup file is removed when nobody is left', () async {
      final store = makeBackup();
      await store.init();
      await store.add(name: 'Solo', sample: _sample(10), voiceIndex: 0);
      await store.backupDone;
      expect(backupFile().existsSync(), isTrue);

      await store.delete(store.people.single.id);
      await store.backupDone;
      expect(backupFile().existsSync(), isFalse);

      // Only me left: still backed up; removing me empties it.
      await store.setMe(_sample(20));
      await store.backupDone;
      expect(backupFile().existsSync(), isTrue);
      expect(readBackup()['people'], isEmpty);
      expect(readBackup()['me'], isNotNull);

      await store.removeMe();
      await store.backupDone;
      expect(backupFile().existsSync(), isFalse);
    });

    test('touch does not write the backup', () async {
      final store = makeBackup();
      await store.init();
      final p = await store.add(name: 'A', sample: _sample(10), voiceIndex: 0);
      await store.backupDone;
      final stamp = backupFile().statSync().modified;
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      await store.touch(p.id, DateTime(2031));
      await store.backupDone;
      expect(backupFile().statSync().modified, stamp);
    });

    test('an existing person is not overwritten by the restore file', () async {
      final store = makeBackup();
      await store.init();
      final p = await store.add(name: 'Mom', sample: _sample(10), voiceIndex: 3);
      await store.backupDone;

      File('${backupDir.path}/people-restore.json').writeAsStringSync(_restoreJson(
        people: [
          _entry(p.id, 'Not Mom', 9, _sample(99)),
          _entry('p123', 'Dad', 1, _sample(50)),
        ],
        me: _entry('me', 'Me', 0, _sample(30)),
      ));
      final again = makeBackup();
      await again.init();
      await again.backupDone;

      expect(again.person(p.id)!.name, 'Mom');
      expect(again.person(p.id)!.voiceIndex, 3);
      expect(again.person(p.id)!.sample.length, 10);
      expect(again.person('p123')!.name, 'Dad');
      expect(again.me!.sample.length, 30);
      expect(File('${backupDir.path}/people-restore.json').existsSync(), isFalse);
    });

    test('the restore file is consumed once', () async {
      final store = makeBackup();
      await store.init();
      File('${backupDir.path}/people-restore.json').writeAsStringSync(
          _restoreJson(people: [_entry('p1', 'First', 0, _sample(10))]));
      await store.init();
      await store.backupDone;
      expect(store.people.single.name, 'First');
      expect(File('${backupDir.path}/people-restore.json').existsSync(), isFalse);

      // Nothing to consume the second time.
      final again = makeBackup();
      await again.init();
      await again.backupDone;
      expect(again.people.single.name, 'First');
      expect(File('${backupDir.path}/people-restore.bad.json').existsSync(), isFalse);
    });

    test('bad restore files add nobody and do not throw', () async {
      Future<void> checkBad(String name, String content) async {
        SharedPreferences.setMockInitialValues({});
        final badPrefs = await SharedPreferences.getInstance();
        final badDir = Directory.systemTemp.createTempSync('family_bad_restore');
        try {
          File('${badDir.path}/people-restore.json').writeAsStringSync(content);
          final store = FamilyStore(
            prefs: badPrefs,
            directory: () async => badDir,
            backupDirectory: () async => badDir,
          );
          await store.init();
          await store.backupDone;
          expect(store.people, isEmpty, reason: name);
          expect(store.me, isNull, reason: name);
          expect(File('${badDir.path}/people-restore.json').existsSync(), isFalse, reason: name);
          expect(File('${badDir.path}/people-restore.bad.json').existsSync(), isTrue, reason: name);
        } finally {
          if (badDir.existsSync()) badDir.deleteSync(recursive: true);
        }
      }

      await checkBad('not json', 'this is { not json');
      await checkBad('wrong version', _restoreJson(version: 2, people: [_entry('p1', 'A', 0, _sample(10))]));
      await checkBad('wrong format', _restoreJson(format: 'other', people: [_entry('p1', 'A', 0, _sample(10))]));
      await checkBad(
        'id escapes the folder',
        _restoreJson(people: [
          _entry('../x', 'Sneak', 0, _sample(10)),
          _entry('p2', 'Fine', 0, _sample(10)),
        ]),
      );
      await checkBad('odd pcm bytes', _restoreJson(people: [
        {
          ..._entry('p1', 'A', 0, _sample(10)),
          'pcm': base64Encode(Uint8List(3)),
        },
      ]));
      await checkBad('empty name', _restoreJson(people: [_entry('p1', '', 0, _sample(10))]));
      await checkBad('wrong type', _restoreJson(people: [
        {
          ..._entry('p1', 'A', 0, _sample(10)),
          'voiceIndex': 'zero',
        },
      ]));
    });

    test('loadFailed writes nothing to the backup folder', () async {
      final broken = FamilyStore(
        prefs: prefs,
        directory: () async => throw const FileSystemException('no access'),
        backupDirectory: () async => backupDir,
      );
      await broken.init();
      expect(broken.loadFailed, isTrue);
      await broken.add(name: 'Ghost', sample: _sample(10), voiceIndex: 0);
      await broken.setMe(_sample(10));
      await broken.forgetAll();
      await broken.backupDone;
      expect(backupDir.listSync(), isEmpty);
    });

    test('skipped entries keep the old backup', () async {
      final store = makeBackup();
      await store.init();
      final a = await store.add(name: 'A', sample: _sample(10), voiceIndex: 0);
      await store.backupDone;
      final goodBackup = backupFile().readAsStringSync();

      // A's sample is unreadable at load: it lands in _skipped.
      final aFile = File('${dir.path}/${a.id}.pcm');
      aFile.deleteSync();
      final partial = await reloadBackup();
      expect(partial.people, isEmpty);

      // A change happens, but the old backup (the only good copy) must stay.
      await partial.setMe(_sample(40));
      await partial.backupDone;
      expect(backupFile().readAsStringSync(), goodBackup);

      // After forgetAll the old backup may be replaced: it now holds only me.
      await partial.forgetAll();
      await partial.backupDone;
      expect(backupFile().existsSync(), isTrue);
      final after = readBackup();
      expect(after['people'], isEmpty);
      expect(after['me'], isNotNull);

      await partial.removeMe();
      await partial.backupDone;
      expect(backupFile().existsSync(), isFalse);
    });

    test('restoring a person whose sample was lost brings them back once', () async {
      final store = makeBackup();
      await store.init();
      final a = await store.add(name: 'A', sample: _sample(10), voiceIndex: 0);
      await store.setMe(_sample(20));
      await store.backupDone;
      File('${dir.path}/${a.id}.pcm').deleteSync();
      File('${dir.path}/me.pcm').deleteSync();
      backupFile().copySync('${backupDir.path}/people-restore.json');
      final restored = await reloadBackup();
      await restored.backupDone;
      expect(restored.people.map((p) => p.name), ['A']);
      expect(restored.me, isNotNull);
      final again = await reloadBackup();
      await again.backupDone;
      expect(again.people.map((p) => p.name), ['A']);
      await again.rename(a.id, 'B');
      await again.backupDone;
      expect(((readBackup()['people'] as List).single as Map)['name'], 'B');
    });

    test('deleting the last readable person keeps the backup of an unreadable one', () async {
      final store = makeBackup();
      await store.init();
      final a = await store.add(name: 'A', sample: _sample(10), voiceIndex: 0);
      final b = await store.add(name: 'B', sample: _sample(10), voiceIndex: 1);
      await store.backupDone;
      File('${dir.path}/${a.id}.pcm').deleteSync();
      final partial = await reloadBackup();
      await partial.delete(b.id);
      await partial.backupDone;
      expect(backupFile().existsSync(), isTrue);
    });

    test('an unreadable own voice keeps the old backup until everyone is forgotten', () async {
      final store = makeBackup();
      await store.init();
      final a = await store.add(name: 'A', sample: _sample(10), voiceIndex: 0);
      await store.setMe(_sample(20));
      await store.backupDone;
      File('${dir.path}/me.pcm').deleteSync();
      final partial = await reloadBackup();
      await partial.rename(a.id, 'B');
      await partial.backupDone;
      expect(readBackup()['me'], isNotNull);
      await partial.forgetAll();
      await partial.backupDone;
      expect(backupFile().existsSync(), isFalse);
    });

    test('many quick changes end with the newest state', () async {
      final store = makeBackup();
      await store.init();
      for (var i = 0; i < 10; i++) {
        await store.add(name: 'P$i', sample: _sample(10), voiceIndex: i);
      }
      final last = store.people.first;
      await store.rename(last.id, 'Newest');
      await store.backupDone;

      final data = readBackup();
      final people = data['people'] as List;
      expect(people.length, 10);
      expect(people.where((e) => (e as Map)['id'] == last.id).single['name'], 'Newest');
      expect(dir.listSync().where((f) => f.path.endsWith('.tmp')), isEmpty);
    });
  });
}
