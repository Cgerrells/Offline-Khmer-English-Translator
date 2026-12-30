import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

/// Answers one request in the worker isolate.
typedef WorkerHandler = Object? Function(String op, Float32List samples);

/// Creates the worker's models from [args] and returns its handler. Runs in the
/// worker isolate, so it must be a top-level or static function.
typedef WorkerSetup = WorkerHandler Function(Object args);

/// One long-lived background isolate that answers audio requests, so slow
/// synchronous native calls don't freeze the screen.
class IsolateWorker {
  IsolateWorker._();

  final ReceivePort _port = ReceivePort();
  final Completer<SendPort> _ready = Completer<SendPort>();
  final Map<int, Completer<Object?>> _pending = {};
  int _nextId = 0;
  bool _dead = false;

  /// Starts the isolate and waits until [setup] has finished there. Throws a
  /// [StateError] when setup fails or the isolate dies first.
  static Future<IsolateWorker> start(WorkerSetup setup, Object args) async {
    final worker = IsolateWorker._();
    worker._port.listen(worker._onMessage);
    try {
      await Isolate.spawn(
        _main,
        (worker._port.sendPort, setup, args),
        onExit: worker._port.sendPort, // sends null
      );
      await worker._ready.future;
    } catch (_) {
      worker._die('failed to start');
      rethrow;
    }
    return worker;
  }

  Future<Object?> request(String op, Float32List samples) async {
    final send = await _ready.future;
    if (_dead) throw StateError('worker has stopped');
    final id = _nextId++;
    final completer = _pending[id] = Completer<Object?>();
    send.send((id, op, TransferableTypedData.fromList([samples])));
    return completer.future;
  }

  void _onMessage(Object? message) {
    switch (message) {
      case SendPort port:
        _ready.complete(port);
      case String setupError:
        if (!_ready.isCompleted) _ready.completeError(StateError(setupError));
      case (int id, bool ok, Object? value):
        final completer = _pending.remove(id);
        if (ok) {
          completer?.complete(value);
        } else {
          completer?.completeError(StateError('$value'));
        }
      case null:
        _die('worker has stopped');
    }
  }

  void _die(String reason) {
    if (_dead) return;
    _dead = true;
    _port.close();
    if (!_ready.isCompleted) _ready.completeError(StateError(reason));
    for (final completer in _pending.values) {
      completer.completeError(StateError(reason));
    }
    _pending.clear();
  }

  static void _main((SendPort, WorkerSetup, Object) start) {
    final (toMain, setup, args) = start;
    final WorkerHandler handler;
    try {
      handler = setup(args);
    } catch (e) {
      toMain.send('$e');
      return;
    }
    final requests = ReceivePort();
    requests.listen((message) {
      final (int id, String op, TransferableTypedData data) =
          message as (int, String, TransferableTypedData);
      try {
        toMain.send((id, true, handler(op, data.materialize().asFloat32List())));
      } catch (e) {
        toMain.send((id, false, '$e'));
      }
    });
    toMain.send(requests.sendPort);
  }
}
