/// A sherpa-onnx model keeps some memory for every new clip length and never
/// returns it, so this frees and recreates the model every [limit] uses, which
/// gives all of it back in under a second.
class RenewingModel<T extends Object> {
  RenewingModel(this._create, this._free, {this._limit = 100}) {
    _model = _create();
  }

  final T Function() _create;
  final void Function(T) _free;
  final int _limit;
  T? _model;
  int _uses = 0;
  bool _closed = false;

  /// Counts a use and returns the model, creating it when the last renewal
  /// failed to. Throws a [StateError] after [close].
  T use() {
    if (_closed) throw StateError('RenewingModel has been closed');
    _uses++;
    return _model ??= _create();
  }

  /// Frees the old model and creates a fresh one once [use] has been called
  /// [_limit] times. A failing create is swallowed; the next [use] retries.
  void renewIfDue() {
    if (_closed || _uses < _limit) return;
    _uses = 0;
    final old = _model;
    _model = null;
    if (old != null) _free(old);
    try {
      _model = _create();
    } catch (_) {
      // The next use() tries again.
    }
  }

  /// Frees the model once; later [renewIfDue] calls do nothing and [use]
  /// throws a [StateError].
  void close() {
    if (_closed) return;
    _closed = true;
    final model = _model;
    _model = null;
    if (model != null) _free(model);
  }
}