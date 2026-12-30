import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Knows whether the device is too hot for the slower, more accurate translator.
/// It is on from Android's "severe" heat until the device is back to "light".
class HeatGuard {
  HeatGuard({Future<int?> Function()? read}) : _read = read ?? _readStatus;

  static const _channel = MethodChannel('khmer_translator/heat');
  static const int _severe = 3;
  static const int _light = 1;

  /// PowerManager.getCurrentThermalStatus, or null where it can't be told.
  static Future<int?> _readStatus() => _channel.invokeMethod<int>('status');

  final Future<int?> Function() _read;
  final ValueNotifier<bool> isHot = ValueNotifier(false);

  /// Asks the device again. Never throws; when it can't tell, nothing changes.
  Future<void> check() async {
    try {
      final status = await _read();
      if (status == null) return;
      if (status >= _severe) isHot.value = true;
      if (status <= _light) isHot.value = false;
    } catch (_) {}
  }
}
