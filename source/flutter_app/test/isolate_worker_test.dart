import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/ondevice/isolate_worker.dart';

WorkerHandler _echo(Object args) => (op, samples) {
      if (op == 'fail') throw StateError('boom');
      if (op == 'exit') Isolate.exit();
      return '$args:$op:${samples.fold<double>(0, (a, b) => a + b)}';
    };

WorkerHandler _badSetup(Object args) => throw StateError('no model');

WorkerHandler _dies(Object args) => Isolate.exit();

void main() {
  test('overlapping requests each get their own answer', () async {
    final worker = await IsolateWorker.start(_echo, 'w');
    final answers = await Future.wait([
      worker.request('a', Float32List.fromList([1, 2])),
      worker.request('b', Float32List.fromList([5])),
    ]);
    expect(answers, ['w:a:3.0', 'w:b:5.0']);
  });

  test('sends only the visible part of a sublist view', () async {
    final worker = await IsolateWorker.start(_echo, 'w');
    final all = Float32List.fromList([100, 1, 2, 100]);
    expect(await worker.request('a', Float32List.sublistView(all, 1, 3)), 'w:a:3.0');
  });

  test('a failing request reports its error and the worker keeps going', () async {
    final worker = await IsolateWorker.start(_echo, 'w');
    await expectLater(worker.request('fail', Float32List(1)), throwsStateError);
    expect(await worker.request('a', Float32List(1)), 'w:a:0.0');
  });

  test('a setup error or a dying isolate makes start throw', () async {
    await expectLater(IsolateWorker.start(_badSetup, ''), throwsStateError);
    await expectLater(IsolateWorker.start(_dies, ''), throwsStateError);
  });

  test('a worker that dies fails open and later requests', () async {
    final worker = await IsolateWorker.start(_echo, 'w');
    await expectLater(worker.request('exit', Float32List(1)), throwsStateError);
    await expectLater(worker.request('a', Float32List(1)), throwsStateError);
  });
}
