import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'hymt_translator.dart';
import 'translator.dart';

/// malloc and free from the process's own libc, as in slow_cores.dart.
final DynamicLibrary _libc = DynamicLibrary.process();
final Pointer<Void> Function(int) _malloc = _libc.lookupFunction<
    Pointer<Void> Function(Size),
    Pointer<Void> Function(int)>('malloc');
final void Function(Pointer<Void>) _free = _libc
    .lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('free');

/// A NUL-terminated copy of [text] in native memory. Free it with [_free].
Pointer<Uint8> _toNativeUtf8(String text) {
  final units = utf8.encode(text);
  final ptr = _malloc(units.length + 1).cast<Uint8>();
  final view = ptr.cast<Uint8>().asTypedList(units.length + 1);
  view.setAll(0, units);
  view[units.length] = 0;
  return ptr;
}

/// The Hy-MT model running in a long-lived isolate, which calls the native
/// library `libhymt.so` one request at a time. The main isolate holds a
/// second handle to the library and uses only `hymt_cancel`, because a
/// running native call blocks the worker isolate.
class NativeHyMtModel implements HyMtModel {
  NativeHyMtModel._();

  int _handle = 0;
  SendPort? _inbox;
  int _nextId = 0;
  bool _workerDead = false;
  _Active? _active;
  late final void Function(Pointer<Void>, int) _cancel;

  /// Opens `libhymt.so` in a worker isolate and loads [path] there. Throws a
  /// [StateError] when the library is missing or the model does not load;
  /// the worker isolate ends in that case. [lowMemory] turns off the native
  /// repack that keeps a private copy of the weights.
  static Future<NativeHyMtModel> load(String path, {bool lowMemory = false}) async {
    final receive = ReceivePort();
    final ready = Completer<void>();
    Object? loadError;
    var handleAddress = 0;
    SendPort? inbox;

    final model = NativeHyMtModel._();
    receive.listen((message) {
      if (message == null) {
        // The worker isolate ended (onExit sends null).
        if (!ready.isCompleted) {
          loadError = 'the worker isolate stopped';
          ready.complete();
        } else {
          receive.close();
          model._workerDied();
        }
        return;
      }
      if (message is! Map) return;
      if (!ready.isCompleted) {
        if (message['ready'] != null) {
          handleAddress = message['ready'] as int;
          inbox = message['inbox'] as SendPort;
        } else {
          loadError = message['error'];
        }
        ready.complete();
        return;
      }
      model._dispatch(message);
    }, onDone: () {
      if (!ready.isCompleted) {
        loadError = 'the worker isolate stopped';
        ready.complete();
      }
      model._workerDied();
    });

    final isolate = await Isolate.spawn(
        _worker, _WorkerArgs(receive.sendPort, path, lowMemory),
        onExit: receive.sendPort); // sends null when the isolate ends
    await ready.future;
    if (loadError != null) {
      isolate.kill(priority: Isolate.immediate);
      receive.close();
      throw StateError('Hy-MT model failed to load: $loadError');
    }

    model._handle = handleAddress;
    model._inbox = inbox!;
    final lib = DynamicLibrary.open('libhymt.so');
    model._cancel = lib.lookupFunction<Void Function(Pointer<Void>, Int32),
        void Function(Pointer<Void>, int)>('hymt_cancel');
    return model;
  }

  @override
  Future<void> run(
    String instruction,
    String text, {
    required bool Function(Uint8List piece) onPiece,
    bool Function()? isCancelled,
  }) {
    // One request at a time: later calls wait their turn, also when an
    // earlier one failed.
    final result = _chain.then((_) => _runOne(instruction, text, onPiece, isCancelled));
    _chain = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<void> _chain = Future<void>.value();

  Future<void> _runOne(String instruction, String text,
      bool Function(Uint8List piece) onPiece, bool Function()? isCancelled) {
    if (_workerDead) {
      throw StateError('The Hy-MT worker isolate stopped');
    }
    final id = ++_nextId;
    final done = Completer<void>();
    late final _Active active;
    active = _Active(
      id: id,
      done: done,
      onPiece: onPiece,
      isCancelled: isCancelled,
      timer: Timer.periodic(const Duration(milliseconds: 100), (_) {
        if (isCancelled != null && isCancelled()) {
          active.cancelled = true;
          active.ignore = true;
          _sendCancel(active);
        }
      }),
    );
    _active = active;
    _inbox!.send({'id': id, 'instruction': instruction, 'text': text});
    return done.future;
  }

  void _dispatch(Map<Object?, Object?> message) {
    final active = _active;
    if (active == null) return;
    if (message['piece'] == active.id) {
      if (active.ignore) return;
      final cancelled = active.isCancelled;
      if (cancelled != null && cancelled()) {
        active.cancelled = true;
        active.ignore = true;
        _sendCancel(active);
        return;
      }
      if (!active.onPiece(message['bytes'] as Uint8List)) {
        active.ignore = true;
        active.stoppedEarly = true;
        _sendCancel(active);
      }
    } else if (message['done'] == active.id) {
      active.timer.cancel();
      _active = null;
      if (active.done.isCompleted) return;
      final code = message['code'] as int? ?? -2;
      if (active.stoppedEarly) {
        active.done.complete();
      } else if (active.cancelled) {
        active.done.completeError(const TranslationCancelled());
      } else if (code == 0) {
        active.done.complete();
      } else if (code == -3) {
        active.done
            .completeError(StateError('The Hy-MT text is too long for the model'));
      } else {
        active.done.completeError(StateError('The Hy-MT translation failed'));
      }
    }
  }

  void _sendCancel(_Active active) {
    if (active.cancelSent) return;
    active.cancelSent = true;
    _cancel(Pointer<Void>.fromAddress(_handle), active.id);
  }

  void _workerDied() {
    _workerDead = true;
    final active = _active;
    if (active != null) {
      _active = null;
      active.timer.cancel();
      if (!active.done.isCompleted) {
        active.done.completeError(StateError('The Hy-MT worker isolate stopped'));
      }
    }
  }
}

/// The one request currently running in the worker isolate.
class _Active {
  _Active({
    required this.id,
    required this.done,
    required this.onPiece,
    required this.isCancelled,
    required this.timer,
  });

  final int id;
  final Completer<void> done;
  final bool Function(Uint8List piece) onPiece;
  final bool Function()? isCancelled;
  final Timer timer;
  bool cancelSent = false;
  bool ignore = false;
  bool cancelled = false;
  bool stoppedEarly = false;
}

class _WorkerArgs {
  _WorkerArgs(this.out, this.path, this.lowMemory);

  final SendPort out;
  final String path;
  final bool lowMemory;
}

/// The worker isolate: opens `libhymt.so`, loads the model, and runs one
/// request at a time, sending each piece and one final message with the last
/// return code.
Future<void> _worker(_WorkerArgs args) async {
  DynamicLibrary lib;
  try {
    lib = DynamicLibrary.open('libhymt.so');
  } catch (e) {
    args.out.send({'error': 'cannot open libhymt.so: $e'});
    return;
  }

  final open = lib.lookupFunction<
      Pointer<Void> Function(Pointer<Uint8>, Int32, Int32, Int32, Int32),
      Pointer<Void> Function(Pointer<Uint8>, int, int, int, int)>('hymt_open');
  final start = lib.lookupFunction<
      Int32 Function(Pointer<Void>, Int32, Pointer<Uint8>, Pointer<Uint8>),
      int Function(Pointer<Void>, int, Pointer<Uint8>, Pointer<Uint8>)>('hymt_start');
  final next = lib.lookupFunction<
      Int32 Function(Pointer<Void>, Pointer<Uint8>, Int32),
      int Function(Pointer<Void>, Pointer<Uint8>, int)>('hymt_next');

  final pathPtr = _toNativeUtf8(args.path);
  final handle = open(pathPtr, 2, 6, 1024, args.lowMemory ? 0 : 1);
  _free(pathPtr.cast());
  if (handle == nullptr) {
    args.out.send({'error': 'hymt_open returned null for ${args.path}'});
    return;
  }

  final inbox = ReceivePort();
  args.out.send({'ready': handle.address, 'inbox': inbox.sendPort});

  final buffer = _malloc(256).cast<Uint8>();
  await for (final message in inbox) {
    final id = (message as Map)['id'] as int;
    final instruction = _toNativeUtf8(message['instruction'] as String);
    final text = _toNativeUtf8(message['text'] as String);
    int code;
    try {
      code = start(handle, id, instruction, text);
      if (code >= 0) {
        var pieces = 0;
        while (true) {
          final n = next(handle, buffer, 256);
          if (n <= 0) {
            code = n;
            break;
          }
          args.out.send({
            'piece': id,
            'bytes': Uint8List.fromList(buffer.asTypedList(n)),
          });
          if (++pieces >= 600) {
            code = -2;
            break;
          }
        }
      }
    } catch (e) {
      code = -2;
    } finally {
      _free(instruction.cast());
      _free(text.cast());
    }
    args.out.send({'done': id, 'code': code});
  }
  _free(buffer.cast());
}
