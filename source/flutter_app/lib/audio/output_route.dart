import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Where audio output (TTS) currently goes.
enum RouteKind { speaker, headphones, unknown }

class OutputRoute {
  const OutputRoute(this.kind, this.name);

  final RouteKind kind;

  /// Human-readable name, e.g. "AirPods Pro", "Phone speaker", "Computer audio".
  final String name;

  bool get isHeadphones => kind == RouteKind.headphones;

  /// Route reported on platforms without route detection (Windows, desktop, tests).
  static const OutputRoute computer = OutputRoute(RouteKind.unknown, 'Computer audio');

  factory OutputRoute.fromMap(Object? raw) {
    if (raw is! Map) return computer;
    final kind = switch (raw['kind']) {
      'speaker' => RouteKind.speaker,
      'headphones' => RouteKind.headphones,
      _ => RouteKind.unknown,
    };
    final name = raw['name'];
    return OutputRoute(
      kind,
      name is String && name.isNotEmpty
          ? name
          : switch (kind) {
              RouteKind.speaker => 'Phone speaker',
              RouteKind.headphones => 'Headphones',
              RouteKind.unknown => 'Audio output',
            },
    );
  }

  @override
  bool operator ==(Object other) =>
      other is OutputRoute && other.kind == kind && other.name == name;

  @override
  int get hashCode => Object.hash(kind, name);

  @override
  String toString() => 'OutputRoute(${kind.name}, $name)';
}

/// Reports the current audio output route and its changes.
///
/// Android: native side in MainActivity.kt (AudioManager devices + AudioDeviceCallback).
/// Other platforms: always [OutputRoute.computer] (kind unknown).
class OutputRouteService {
  OutputRouteService({bool? useNativeChannel})
      : _native = useNativeChannel ??
            (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    _controller = StreamController<OutputRoute>.broadcast(
      onListen: _subscribe,
      onCancel: _unsubscribe,
    );
  }

  static const MethodChannel _method = MethodChannel('khmer_translator/audio_route');
  static const EventChannel _events = EventChannel('khmer_translator/audio_route_events');

  final bool _native;
  late final StreamController<OutputRoute> _controller;
  StreamSubscription<dynamic>? _sub;
  OutputRoute? _last;
  bool _disposed = false;

  /// Emits whenever the route changes (on Android, also once right after listening).
  Stream<OutputRoute> get changes => _controller.stream;

  /// The most recently known route, or null before the first query/event.
  OutputRoute? get last => _last;

  Future<OutputRoute> current() async {
    if (!_native) return _last = OutputRoute.computer;
    try {
      final raw = await _method.invokeMethod<Object?>('current');
      return _last = OutputRoute.fromMap(raw);
    } on MissingPluginException {
      return _last = OutputRoute.computer;
    } on PlatformException {
      return _last ?? OutputRoute.computer;
    }
  }

  void _subscribe() {
    if (!_native || _disposed || _sub != null) return;
    _sub = _events.receiveBroadcastStream().listen(
      (raw) {
        final route = OutputRoute.fromMap(raw);
        if (route == _last) return;
        _last = route;
        if (!_controller.isClosed) _controller.add(route);
      },
      onError: (Object _) {/* keep last known route */},
    );
  }

  void _unsubscribe() {
    _sub?.cancel();
    _sub = null;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _unsubscribe();
    _controller.close();
  }
}
