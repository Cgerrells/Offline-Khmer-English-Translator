import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/ondevice/careful_search.dart';
import 'package:khmer_translator/ai/ondevice/combine_listeners.dart';

void main() {
  test('carefulSearch matches the reference cases', () async {
    final data = jsonDecode(
            File('test/data/careful_cases.json').readAsStringSync())
        as Map<String, dynamic>;
    final blank = data['blank'] as int;
    final end = data['end'] as int;
    final forbidden = (data['forbidden'] as List).cast<int>().toSet();
    final vocab = data['vocab'] as int;
    final cases = data['cases'] as List;
    for (var i = 0; i < cases.length; i++) {
      final c = cases[i] as Map<String, dynamic>;
      final rows = (c['frames'] as List)
          .map((r) => (r as List).cast<double>())
          .toList();
      final lp = Float32List(rows.length * vocab);
      for (var t = 0; t < rows.length; t++) {
        for (var v = 0; v < vocab; v++) {
          lp[t * vocab + v] = rows[t][v];
        }
      }
      final frames = HeardFrames(lp, rows.length, vocab);
      final table = (c['table'] as List)
          .map((r) => (r as List).cast<double>())
          .toList();
      final calls = <List<int>>[];
      Future<({List<int> ids, List<double> values, double end})> step(
          int last, int position) async {
        calls.add([last, position]);
        final row = table[(last * 3 + position) % table.length];
        final ids = List.generate(vocab, (id) => id)
            .where((id) => !forbidden.contains(id))
            .toList()
          ..sort((a, b) => row[b].compareTo(row[a]));
        final top = ids.take(3).toList();
        return (
          ids: top,
          values: top.map((id) => row[id]).toList(),
          end: row[1],
        );
      }

      final result =
          await carefulSearch(frames, step, blank: blank, end: end);
      expect(result, (c['expected'] as List).cast<int>(), reason: 'case $i');
      expect(
        calls,
        (c['calls'] as List).map((p) => (p as List).cast<int>()).toList(),
        reason: 'case $i',
      );
    }
  });

  test('a cancelled search returns an empty list and never calls step',
      () async {
    final lp = Float32List(2 * 3)
      ..fillRange(0, 6, -5);
    final frames = HeardFrames(lp, 2, 3);
    var steps = 0;
    Future<({List<int> ids, List<double> values, double end})> step(
        int last, int position) async {
      steps++;
      return (ids: [2], values: [0.5], end: -1.0);
    }

    final result = await carefulSearch(frames, step, isCancelled: () => true);
    expect(result, isEmpty);
    expect(steps, 0);
  });
}