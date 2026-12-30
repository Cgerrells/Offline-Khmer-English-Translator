import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'conversation_store.dart';

/// Keeps the sound clip of a line as a WAV file, plus a `lines.json` text file
/// saying what was shown for each recorded line.
///
/// All calls go through one queue so they run one after another in call order.
/// WAV files are written to a `.tmp` file first, flushed, then renamed, so an
/// interrupted write never leaves a half-written clip. The folder is made on
/// the first [add] only. Only `.wav`, `.tmp` and `lines.json` directly inside
/// the folder are ever touched. Failures are only debugPrint-ed; nothing throws.
class RecordingStore {
  RecordingStore({required Directory directory, this.maxBytes = 500 * 1024 * 1024})
      // ignore: prefer_initializing_formals
      : _directory = directory;

  /// The folder holding the clips.
  final Directory _directory;

  /// The most total bytes of WAV the folder may hold.
  final int maxBytes;

  File get _linesFile => File('${_directory.path}${Platform.pathSeparator}lines.json');
  File get _linesTmp => File('${_linesFile.path}.tmp');

  /// Android: `<getExternalStorageDirectory()>/recordings`, so the files can
  /// be copied over USB. Other platforms: `<getApplicationSupportDirectory()>/recordings`.
  /// Null when storage is unavailable.
  static Future<RecordingStore?> open() async {
    try {
      Directory dir;
      if (defaultTargetPlatform == TargetPlatform.android) {
        final external = await getExternalStorageDirectory();
        if (external == null) return null;
        dir = external;
      } else {
        dir = await getApplicationSupportDirectory();
      }
      return RecordingStore(directory: Directory('${dir.path}${Platform.pathSeparator}recordings'));
    } catch (e) {
      debugPrint('RecordingStore: storage unavailable ($e); no recordings store.');
      return null;
    }
  }

  /// Name for a clip: 'yyyyMMdd-HHmmss-SSS.wav' from its local start time.
  static String nameFor(DateTime startedAt) {
    String two(int n) => n.toString().padLeft(2, '0');
    String three(int n) => n.toString().padLeft(3, '0');
    return '${startedAt.year.toString().padLeft(4, '0')}'
        '${two(startedAt.month)}${two(startedAt.day)}'
        '-'
        '${two(startedAt.hour)}${two(startedAt.minute)}${two(startedAt.second)}'
        '-${three(startedAt.millisecond)}.wav';
  }

  /// Calls run one after another in call order.
  Future<void> _chain = Future<void>.value();

  /// The text of the last successful `lines.json` write, so the same text is
  /// not rewritten.
  String? _lastWritten;

  /// True when a [add] has made the folder, so sync/deleteAll know whether to
  /// do anything on a missing folder.
  bool _folderCreated = false;

  /// Queues the WAV under [name]; does nothing when the name is bad or the
  /// clip would push the folder over [maxBytes] in total.
  Future<void> add(String name, Uint8List wav) {
    _chain = _chain.then((_) => _add(name, wav));
    return _chain;
  }

  Future<void> _add(String name, Uint8List wav) async {
    try {
      if (!_isGoodName(name)) {
        debugPrint('RecordingStore: refusing bad name "$name".');
        return;
      }
      final file = File('${_directory.path}${Platform.pathSeparator}$name');
      if (!_folderCreated) {
        await _directory.create(recursive: true);
        _folderCreated = true;
      }
      var total = wav.length;
      for (final entity in _directory.listSync()) {
        if (entity is File && entity.path.endsWith('.wav')) {
          if (entity.path == file.path) continue;
          total += await entity.length();
        }
      }
      if (total > maxBytes) {
        debugPrint('RecordingStore: $name skipped, would exceed maxBytes ($total > $maxBytes).');
        return;
      }
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsBytes(wav, flush: true);
      await tmp.rename(file.path);
    } catch (e) {
      debugPrint('RecordingStore: could not save $name ($e)');
    }
  }

  /// The sound of clip [name], or null when it is not there. Queued like the rest.
  Future<Uint8List?> read(String name) {
    final result = _chain.then((_) async {
      try {
        if (!_isGoodName(name)) return null;
        final file = File('${_directory.path}${Platform.pathSeparator}$name');
        return file.existsSync() ? await file.readAsBytes() : null;
      } catch (e) {
        debugPrint('RecordingStore: could not read $name ($e)');
        return null;
      }
    });
    _chain = result;
    return result;
  }

  /// Writes `lines.json`: the conversation with only the lines that have a
  /// recording (only the speakers of those lines). No such lines: deletes
  /// lines.json. With [sweep], also deletes every `.wav` (and `.tmp`) that no
  /// line uses. Does nothing when the folder is missing (and does not create it).
  Future<void> sync(SavedConversation c, {bool sweep = false}) {
    _chain = _chain.then((_) => _sync(c, sweep: sweep));
    return _chain;
  }

  Future<void> _sync(SavedConversation c, {required bool sweep}) async {
    try {
      if (!_directory.existsSync()) return;
      final recorded = c.lines.where((l) => l.recording != null).toList();
      final usedNames = recorded.map((l) => l.recording!).toSet();
      final speakerIds = recorded.map((l) => l.speakerId).toSet();

      if (recorded.isEmpty) {
        if (_linesFile.existsSync()) await _linesFile.delete();
        _lastWritten = null;
      } else {
        final text = jsonEncode(SavedConversation(
          speakers: c.speakers.where((s) => speakerIds.contains(s.id)).toList(),
          lines: recorded,
          nextSpeakerNumber: c.nextSpeakerNumber,
        ).toJson());
        if (text != _lastWritten || !_linesFile.existsSync()) {
          await _linesTmp.writeAsString(text, flush: true);
          await _linesTmp.rename(_linesFile.path);
          _lastWritten = text;
        }
      }

      if (sweep) {
        for (final entity in _directory.listSync()) {
          if (entity is! File) continue;
          final name = entity.path.split(Platform.pathSeparator).last;
          if (name == 'lines.json') continue;
          if (!name.endsWith('.wav') && !name.endsWith('.tmp')) continue;
          final base = name.endsWith('.tmp')
              ? name.substring(0, name.length - 4)
              : name;
          if (usedNames.contains(base)) continue;
          await entity.delete();
        }
      }
    } catch (e) {
      debugPrint('RecordingStore: could not sync recordings ($e)');
    }
  }

  /// Deletes every recording and lines.json. Does nothing when the folder is
  /// missing (and does not create it).
  Future<void> deleteAll() {
    _chain = _chain.then((_) async {
      try {
        if (!_directory.existsSync()) return;
        for (final entity in _directory.listSync()) {
          if (entity is! File) continue;
          final name = entity.path.split(Platform.pathSeparator).last;
          if (name == 'lines.json' || name.endsWith('.wav') || name.endsWith('.tmp')) {
            await entity.delete();
          }
        }
        _lastWritten = null;
      } catch (e) {
        debugPrint('RecordingStore: could not delete recordings ($e)');
      }
    });
    return _chain;
  }

  /// A good name has no slash, no backslash and no '..'.
  static bool _isGoodName(String name) =>
      name.isNotEmpty &&
      !name.contains('/') &&
      !name.contains('\\') &&
      !name.contains('..');
}