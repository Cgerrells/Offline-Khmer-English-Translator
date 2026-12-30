import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/ondevice/engine_loader.dart';

void main() {
  test('reads each weights file whole and skips missing ones', () async {
    final dir = Directory.systemTemp.createTempSync('weights');
    addTearDown(() => dir.deleteSync(recursive: true));
    for (final (name, size) in [('nllb', 3000000), ('krama', 1 << 20)]) {
      Directory('${dir.path}/$name').createSync();
      File('${dir.path}/$name/weights.bin').writeAsBytesSync(List.filled(size, 7));
    }

    final read = await warmUpWeights([
      '${dir.path}/none/model.onnx',
      '${dir.path}/nllb/decoder_kv.onnx',
      '${dir.path}/krama/encoder.int8.onnx',
    ]);

    expect(read, 3000000 + (1 << 20));
  });
}
