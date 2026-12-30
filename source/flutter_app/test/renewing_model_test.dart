import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/ondevice/renewing_model.dart';

/// A stand-in for a native sherpa model: counts how often it was made and
/// freed, and logs every event into a shared list so tests can check order.
class FakeModel {
  FakeModel(this.name, this._events);

  final String name;
  final List<String> _events;
  bool freed = false;

  void free() {
    freed = true;
    _events.add('free:$name');
  }
}

class FakeFactory {
  FakeFactory(this._events, {this.failOn = const {}});

  final List<String> _events;
  final Set<int> failOn; // 1-based create calls that throw
  int created = 0;

  FakeModel make() {
    created++;
    _events.add('create:$created');
    if (failOn.contains(created)) throw StateError('create $created failed');
    return FakeModel('$created', _events);
  }
}

void main() {
  late List<String> events;

  setUp(() => events = <String>[]);

  test('the constructor creates the model at once', () {
    final factory = FakeFactory(events);
    final model = RenewingModel(factory.make, (m) => m.free());
    expect(model.use().name, '1');
    expect(events, ['create:1']);
  });

  test('a failing constructor create throws to the caller', () {
    final factory = FakeFactory(events, failOn: {1});
    expect(() => RenewingModel(factory.make, (m) => m.free()), throwsStateError);
  });

  test('no renewal before the limit', () {
    final factory = FakeFactory(events);
    final model = RenewingModel(factory.make, (m) => m.free(), limit: 3);
    for (var i = 0; i < 2; i++) {
      model.use();
      model.renewIfDue();
    }
    expect(factory.created, 1);
    expect(events, ['create:1']);
  });

  test('renews at the limit, freeing the old model first', () {
    final factory = FakeFactory(events);
    final model = RenewingModel(factory.make, (m) => m.free(), limit: 3);
    final first = model.use();
    model.use();
    model.use();
    model.renewIfDue();
    expect(events, ['create:1', 'free:1', 'create:2']);
    expect(first.freed, isTrue);
    final second = model.use();
    expect(second.name, '2');
    expect(second.freed, isFalse);
  });

  test('a failed renewal create is swallowed and use() retries', () {
    final factory = FakeFactory(events, failOn: {2});
    final model = RenewingModel(factory.make, (m) => m.free(), limit: 1);
    model.use();
    model.renewIfDue(); // create #2 fails, swallowed
    expect(events, ['create:1', 'free:1', 'create:2']);
    final again = model.use(); // retries and succeeds
    expect(again.name, '3');
    expect(events, ['create:1', 'free:1', 'create:2', 'create:3']);
  });

  test('renewIfDue before any use still counts from zero', () {
    final factory = FakeFactory(events);
    final model = RenewingModel(factory.make, (m) => m.free(), limit: 1);
    model.renewIfDue(); // no uses yet: nothing happens
    expect(events, ['create:1']);
  });

  test('close frees the model once and shuts the model down', () {
    final factory = FakeFactory(events);
    final model = RenewingModel(factory.make, (m) => m.free(), limit: 1);
    final first = model.use();
    model.close();
    expect(events, ['create:1', 'free:1']);
    expect(first.freed, isTrue);
    model.close(); // second close does not free again
    model.renewIfDue(); // does nothing after close
    expect(events, ['create:1', 'free:1']);
    expect(() => model.use(), throwsStateError);
  });

  test('close after a failed renewal frees nothing and still shuts down', () {
    final factory = FakeFactory(events, failOn: {2});
    final model = RenewingModel(factory.make, (m) => m.free(), limit: 1);
    model.use();
    model.renewIfDue(); // create fails, model is null
    model.close();
    expect(events, ['create:1', 'free:1', 'create:2']);
    expect(() => model.use(), throwsStateError);
  });
}