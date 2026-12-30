"""Move the big weights of ONNX models into one file that ONNX Runtime reads in place.

Weights inside an .onnx file are copied into the app's own memory, which Android cannot take back,
so it closes the app when memory runs out. Weights in a separate file are mapped instead: Android can
drop them and read them again. Weights that appear in several models are stored once.
The numbers do not change.

Usage (the output folder must not be a source folder):
  python make_shared_weights.py OUT/nllb nllb/encoder_model_quantized.onnx nllb/decoder_kv.onnx
  python make_shared_weights.py OUT/krama krama/encoder.int8.onnx
Every model must stay in the same folder as its weights.bin.
"""
import hashlib
import os
import sys

import onnx
from onnx import TensorProto

NAME = 'weights.bin'
PAGE = 4096  # each weight starts on a page of its own, as mapping needs
SMALL = 65536  # smaller weights stay inside the model file

out, sources = sys.argv[1], sys.argv[2:]
os.makedirs(out, exist_ok=True)
for source in sources:
    if os.path.exists(os.path.join(out, os.path.basename(source))):
        sys.exit(f'{os.path.basename(source)} is already in {out}')


def weights(graph):
    yield from graph.initializer
    for node in graph.node:
        for attribute in node.attribute:
            if attribute.type == onnx.AttributeProto.GRAPH:
                yield from weights(attribute.g)


places, shared = {}, 0
with open(os.path.join(out, NAME), 'xb') as file:
    for source in sources:
        model = onnx.load(source)
        for tensor in weights(model.graph):
            data = tensor.raw_data
            if len(data) < SMALL:
                continue
            key = hashlib.sha256(data).digest()
            if key in places:
                shared += len(data)
            else:
                file.write(b'\0' * (-file.tell() % PAGE))
                places[key] = file.tell()
                file.write(data)
            tensor.ClearField('raw_data')
            tensor.data_location = TensorProto.EXTERNAL
            for name, value in (('location', NAME), ('offset', places[key]), ('length', len(data))):
                tensor.external_data.add(key=name, value=str(value))
        onnx.save(model, os.path.join(out, os.path.basename(source)))
print(f'{NAME}: {os.path.getsize(os.path.join(out, NAME)) / 1e6:.0f} MB, stored once instead of twice: {shared / 1e6:.0f} MB')
