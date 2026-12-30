import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/ondevice/overlap_splitter.dart';

/// One case from test/fixtures/overlap_cases.json.
class Case {
  Case(this.name, this.samples, this.people, this.windows, this.separated,
      this.tracks);

  final String name;
  final int samples;
  final List<List<List<double>>> people;
  final List<List<List<int>>> windows;
  final List<List<int>> separated;
  final List<List<List<double>>>? tracks;
}

List<Case> loadCases() {
  final raw =
      File('test/fixtures/overlap_cases.json').readAsStringSync();
  final list = (jsonDecode(raw) as List)
      .map((c) => Case(
            c['name'] as String,
            c['samples'] as int,
            (c['people'] as List)
                .map((p) => (p as List)
                    .map((seg) => (seg as List).map((v) => (v as num).toDouble()).toList())
                    .toList())
                .toList(),
            (c['windows'] as List)
                .map((w) => (w as List)
                    .map((r) => (r as List).map((v) => v as int).toList())
                    .toList())
                .toList(),
            (c['separated'] as List)
                .map((s) => (s as List).map((v) => v as int).toList())
                .toList(),
            c['tracks'] == null
                ? null
                : (c['tracks'] as List)
                    .map((t) => (t as List)
                        .map((r) => (r as List).map((v) => (v as num).toDouble()).toList())
                        .toList())
                    .toList(),
          ))
      .toList();
  return list;
}

/// Builds the clip: each person is a constant-amplitude (DC) segment at
/// [loudness] over [start, end); the clip is the sum of the three people.
Float32List buildClip(Case c) {
  final n = c.samples;
  final people = List<Float32List>.generate(3, (_) => Float32List(n));
  for (var p = 0; p < 3; p++) {
    for (final seg in c.people[p]) {
      for (var t = seg[0].round(); t < seg[1].round(); t++) {
        people[p][t] = seg[2];
      }
    }
  }
  final x = Float32List(n);
  for (var t = 0; t < n; t++) {
    x[t] = people[0][t] + people[1][t] + people[2][t];
  }
  return x;
}

/// Fake who-talks model: for the i-th call, returns log(0.9) at the frame's
/// class and log(0.1/6) elsewhere, using the i-th fixture window's class
/// runs. Checks every window is exactly 160000 samples.
WhoTalks fakeWhoTalks(Case c) {
  var call = 0;
  return (Float32List window) async {
    expect(window.length, 160000, reason: 'window ${c.name} call $call');
    final runs = c.windows[call];
    call++;
    final classes = <int>[];
    for (final run in runs) {
      for (var i = 0; i < run[1]; i++) {
        classes.add(run[0]);
      }
    }
    final y = Float32List(classes.length * 7);
    final loud = math.log(0.9);
    final quiet = math.log(0.1 / 6);
    for (var f = 0; f < classes.length; f++) {
      for (var cc = 0; cc < 7; cc++) {
        y[f * 7 + cc] = cc == classes[f] ? loud : quiet;
      }
    }
    return y;
  };
}

/// Fake separation model: the i-th call must receive exactly x[u:v] of the
/// i-th expected call. Returns people 0 and 1 cut to [u, v), swapped on the
/// 1st, 3rd, 5th... call.
SeparateVoices fakeSeparate(Case c, Float32List x) {
  var call = 0;
  return (Float32List mixed) async {
    final expected = c.separated[call];
    final i = call;
    call++;
    final u = expected[0];
    final v = expected[1];
    expect(mixed.length, v - u, reason: 'separate ${c.name} call length');
    for (var t = 0; t < mixed.length; t++) {
      expect(mixed[t], x[u + t], reason: 'separate ${c.name} call $t');
    }
    Float32List cut(int p) => Float32List.sublistView(c._people[p], u, v);
    return i.isEven ? [cut(1), cut(0)] : [cut(0), cut(1)];
  };
}

extension on Case {
  List<Float32List> get _people {
    final n = samples;
    return List<Float32List>.generate(3, (p) {
      final arr = Float32List(n);
      for (final seg in people[p]) {
        for (var t = seg[0].round(); t < seg[1].round(); t++) {
          arr[t] = seg[2];
        }
      }
      return arr;
    });
  }
}

/// Expands expected runs [start, end, value] into a full-length sample list.
Float32List expandRuns(List<List<double>> runs, int length) {
  final out = Float32List(length);
  for (final r in runs) {
    for (var t = r[0].round(); t < r[1].round(); t++) {
      out[t] = r[2];
    }
  }
  return out;
}

void main() {
  final cases = loadCases();

  test('every fixture case matches', () async {
    for (final c in cases) {
      final x = buildClip(c);
      var separateCalls = 0;
      final separate = fakeSeparate(c, x);
      final splitter = OverlapSplitter(
        whoTalks: fakeWhoTalks(c),
        separate: (mixed) async {
          separateCalls++;
          return separate(mixed);
        },
      );
      final result = await splitter.tracks(x);
      if (c.tracks == null) {
        expect(result, isNull, reason: c.name);
      } else {
        expect(result, hasLength(2), reason: c.name);
        for (var s = 0; s < 2; s++) {
          final expected = expandRuns(c.tracks![s], c.samples);
          expect(result![s].length, expected.length, reason: '${c.name} $s');
          for (var t = 0; t < expected.length; t++) {
            expect(result[s][t], closeTo(expected[t], 1e-4),
                reason: '${c.name} track $s sample $t');
          }
        }
      }
      expect(separateCalls, c.separated.length,
          reason: '${c.name} separate call count');
    }
  });

  test('trim removes quiet ends, keeps 3200 samples of pad', () {
    // 48000 samples: quiet (0.001) for the first 9600, loud (0.5) for the
    // middle 28800, quiet again for the last 9600. Loud blocks are 20..79,
    // so the result starts at 20*480 - 3200 = 6400 and ends at
    // 80*480 + 3200 = 41600.
    final track = Float32List(48000);
    for (var t = 0; t < track.length; t++) {
      track[t] = (t >= 9600 && t < 38400) ? 0.5 : 0.001;
    }
    final trimmed = OverlapSplitter.trim(track);
    expect(trimmed.start, 6400);
    expect(trimmed.samples.length, 41600 - 6400);
    expect(trimmed.samples[0], track[6400]);
    expect(trimmed.samples[trimmed.samples.length - 1], track[41599]);
  });

  test('trim of an all-silent track keeps the whole track', () {
    final track = Float32List(10000);
    final trimmed = OverlapSplitter.trim(track);
    expect(trimmed.start, 0);
    expect(trimmed.samples.length, 10000);
  });

  test('an empty clip returns null without calling any model', () async {
    var calls = 0;
    final splitter = OverlapSplitter(
      whoTalks: (w) async {
        calls++;
        return Float32List(0);
      },
      separate: (m) async {
        calls++;
        return [m, m];
      },
    );
    expect(await splitter.tracks(Float32List(0)), isNull);
    expect(await splitter.tracks(Float32List(100)), isNull);
    expect(calls, 0);
  });
}