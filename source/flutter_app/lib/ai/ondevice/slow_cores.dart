import 'dart:ffi';
import 'dart:io';

/// Android-only CPU affinity helpers, built on the process's own libc.
///
/// The tablet's big cores are faster than its little ones, and a thread that
/// creates native worker threads (ONNX Runtime, sherpa-onnx) inherits the
/// creating thread's affinity mask. Pinning the creating thread to the slow
/// cores keeps the model's threads off the fast ones.

final DynamicLibrary _libc = DynamicLibrary.process();

/// A bit for every core whose capacity is lower than the highest one.
///
/// Returns 0 when any value is null, the list is empty, or all are equal.
int slowCoreMask(List<int?> capacities) {
  if (capacities.isEmpty) return 0;
  var highest = -1;
  for (final capacity in capacities) {
    if (capacity == null) return 0;
    if (capacity > highest) highest = capacity;
  }
  var mask = 0;
  for (var i = 0; i < capacities.length; i++) {
    if (capacities[i]! < highest) mask |= 1 << i;
  }
  return mask;
}

/// Reads `/sys/devices/system/cpu/cpu<N>/cpu_capacity` for N = 0, 1, ...
/// until a `cpu<N>` folder is missing. Any error, or not Android: 0.
int readSlowCoreMask() {
  if (!Platform.isAndroid) return 0;
  try {
    final capacities = <int?>[];
    for (var n = 0;; n++) {
      final folder = '/sys/devices/system/cpu/cpu$n';
      if (!Directory(folder).existsSync()) break;
      final file = File('$folder/cpu_capacity');
      capacities.add(file.existsSync() ? int.tryParse(file.readAsStringSync().trim()) : null);
    }
    return slowCoreMask(capacities);
  } catch (_) {
    return 0;
  }
}

/// Runs [work] with the calling thread pinned to [mask] slow cores.
///
/// A mask of 0 just runs [work]. Otherwise the thread's current affinity is
/// read with libc `sched_getaffinity`, replaced with [mask] via
/// `sched_setaffinity`, and restored in a `finally`. When a libc call fails,
/// [work] runs normally.
T onSlowCores<T>(int mask, T Function() work) {
  if (mask == 0) return work();
  final old = _pin(mask);
  try {
    return work();
  } finally {
    if (old != null) _restore(old);
  }
}

/// Pins the calling thread to [mask] and returns the previous mask, or null
/// when any libc call failed.
int? _pin(int mask) {
  try {
    final getAffinity = _libc.lookupFunction<
        Int32 Function(Int32, Size, Pointer<Uint64>),
        int Function(int, int, Pointer<Uint64>)>('sched_getaffinity');
    final setAffinity = _libc.lookupFunction<
        Int32 Function(Int32, Size, Pointer<Uint64>),
        int Function(int, int, Pointer<Uint64>)>('sched_setaffinity');
    final malloc = _libc.lookupFunction<
        Pointer<Void> Function(Size),
        Pointer<Void> Function(int)>('malloc');
    final free = _libc.lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)>('free');
    final ptr = malloc(8);
    if (ptr == nullptr) return null;
    try {
      final maskPtr = ptr.cast<Uint64>();
      if (getAffinity(0, 8, maskPtr) != 0) return null;
      final old = maskPtr.value;
      maskPtr.value = mask;
      if (setAffinity(0, 8, maskPtr) != 0) return null;
      return old;
    } finally {
      free(ptr);
    }
  } catch (_) {
    return null;
  }
}

/// Restores the calling thread's affinity to [old]. Never throws.
void _restore(int old) {
  try {
    final setAffinity = _libc.lookupFunction<
        Int32 Function(Int32, Size, Pointer<Uint64>),
        int Function(int, int, Pointer<Uint64>)>('sched_setaffinity');
    final malloc = _libc.lookupFunction<
        Pointer<Void> Function(Size),
        Pointer<Void> Function(int)>('malloc');
    final free = _libc.lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)>('free');
    final ptr = malloc(8);
    if (ptr == nullptr) return;
    try {
      final maskPtr = ptr.cast<Uint64>();
      maskPtr.value = old;
      setAffinity(0, 8, maskPtr);
    } finally {
      free(ptr);
    }
  } catch (_) {}
}