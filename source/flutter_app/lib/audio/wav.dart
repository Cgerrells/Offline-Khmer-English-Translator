import 'dart:typed_data';

/// Encodes mono 16-bit PCM samples as a canonical 44-byte-header RIFF/WAVE file.
///
/// Multi-byte fields and samples are written
/// little-endian regardless of the host byte order.
Uint8List encodeWav(Int16List samples, {int sampleRate = 16000}) {
  const channels = 1;
  const bitsPerSample = 16;
  const blockAlign = channels * bitsPerSample ~/ 8;
  final byteRate = sampleRate * blockAlign;
  final dataSize = samples.length * blockAlign;

  final bytes = Uint8List(44 + dataSize);
  final b = ByteData.sublistView(bytes);

  void ascii(int offset, String s) {
    for (var i = 0; i < s.length; i++) {
      bytes[offset + i] = s.codeUnitAt(i);
    }
  }

  ascii(0, 'RIFF');
  b.setUint32(4, 36 + dataSize, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  b.setUint32(16, 16, Endian.little); // fmt chunk size
  b.setUint16(20, 1, Endian.little); // PCM
  b.setUint16(22, channels, Endian.little);
  b.setUint32(24, sampleRate, Endian.little);
  b.setUint32(28, byteRate, Endian.little);
  b.setUint16(32, blockAlign, Endian.little);
  b.setUint16(34, bitsPerSample, Endian.little);
  ascii(36, 'data');
  b.setUint32(40, dataSize, Endian.little);

  var o = 44;
  for (var i = 0; i < samples.length; i++, o += 2) {
    b.setInt16(o, samples[i], Endian.little);
  }
  return bytes;
}
