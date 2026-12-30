import 'dart:typed_data';

/// Converts a raw little-endian PCM16 byte stream (as delivered by `record`'s
/// `startStream`) into mono samples at [outputRate].
///
/// * Byte chunks may have odd lengths: a trailing byte is carried into the next call.
/// * Interleaved multi-channel input is averaged to mono; a partial frame is carried too.
/// * If the input rate differs from [outputRate], a streaming linear resampler is used.
class Pcm16Decoder {
  Pcm16Decoder({this.outputRate = 16000});

  final int outputRate;

  int _inRate = 16000;
  int _channels = 1;
  final List<int> _carry = []; // leftover bytes (< one whole frame)
  _Resampler? _resampler;

  int get inputRate => _inRate;
  int get channels => _channels;

  /// Sets the input format. A no-op if it is unchanged (so carried bytes stay aligned).
  void configure({required int sampleRate, required int channels}) {
    final rate = sampleRate > 0 ? sampleRate : outputRate;
    final ch = channels > 0 ? channels : 1;
    if (rate == _inRate && ch == _channels) return;
    _inRate = rate;
    _channels = ch;
    _carry.clear();
    _resampler = _inRate == outputRate ? null : _Resampler(_inRate, outputRate);
  }

  /// Back to [outputRate] mono with no carried bytes (start of a new stream).
  void reset() {
    _inRate = outputRate;
    _channels = 1;
    _carry.clear();
    _resampler = null;
  }

  /// Clears resampler history (after a pause/flush). Byte alignment is kept.
  void resetFilter() => _resampler?.reset();

  Int16List convert(Uint8List bytes) {
    Uint8List data = bytes;
    if (_carry.isNotEmpty) {
      data = Uint8List(_carry.length + bytes.length)
        ..setRange(0, _carry.length, _carry)
        ..setRange(_carry.length, _carry.length + bytes.length, bytes);
      _carry.clear();
    }
    final frameBytes = 2 * _channels;
    final frames = data.length ~/ frameBytes;
    final used = frames * frameBytes;
    if (used < data.length) _carry.addAll(data.sublist(used));
    if (frames == 0) return Int16List(0);

    final bd = ByteData.sublistView(data);
    final out = Int16List(frames);
    if (_channels == 1) {
      for (var i = 0; i < frames; i++) {
        out[i] = bd.getInt16(i * 2, Endian.little);
      }
    } else {
      final ch = _channels;
      for (var f = 0; f < frames; f++) {
        var sum = 0;
        for (var c = 0; c < ch; c++) {
          sum += bd.getInt16((f * ch + c) * 2, Endian.little);
        }
        out[f] = sum ~/ ch;
      }
    }
    final r = _resampler;
    return r == null ? out : r.process(out);
  }
}

/// Streaming linear resampler (only used if the platform can't deliver [to] Hz).
class _Resampler {
  _Resampler(int from, int to) : _step = from / to;

  final double _step;
  double _pos = 0; // read position in input samples, relative to the current buffer
  int? _prev; // last sample of the previous buffer (index -1)

  void reset() {
    _pos = 0;
    _prev = null;
  }

  Int16List process(Int16List input) {
    if (input.isEmpty) return Int16List(0);
    final out = <int>[];
    final prev = (_prev ?? input[0]).toDouble();
    var p = _pos;
    final last = input.length - 1;
    while (p <= last) {
      final i = p.floor();
      final frac = p - i;
      final a = i < 0 ? prev : input[i].toDouble();
      final b = (i + 1 <= last) ? input[i + 1].toDouble() : a;
      out.add((a + (b - a) * frac).round().clamp(-32768, 32767));
      p += _step;
    }
    // Positions in (last, last+1) need the next buffer's first sample.
    _prev = input[last];
    _pos = p - input.length;
    return Int16List.fromList(out);
  }
}
