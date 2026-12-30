"""Turns sound.onnx (from make_khmer_voice.py) into sound-fixed.onnx, which makes Khmer
speech faster on the tablet: XNNPACK, the fast library, only takes 2-D convolutions with a
fixed size. Then it checks the sound is the same.

Keep full precision. Half precision is twice as fast and passes this check on a PC, but
on the tablet XNNPACK then makes badly distorted speech.

python make_fast_sound.py folder_with_plan_and_sound
"""
import sys
from pathlib import Path

import numpy as np
import onnx
import onnxruntime as ort
from onnx import TensorProto, helper, numpy_helper, shape_inference

FRAMES, OVERLAP, HOP = 120, 12, 256  # as in lib/tts/khmer_voice.dart
folder = Path(sys.argv[1])
model = onnx.load(str(folder / "sound.onnx"))
graph = model.graph
weights = {i.name: numpy_helper.to_array(i) for i in graph.initializer}
kernels = {n.input[1] for n in graph.node if n.op_type in ("Conv", "ConvTranspose")}

for item in graph.initializer:
    value = weights[item.name]
    if item.name in kernels:
        value = value[:, :, None, :]
    item.CopyFrom(numpy_helper.from_array(value, item.name))

for node in graph.node:
    for a in node.attribute:
        if a.name in ("kernel_shape", "strides", "dilations"):
            a.ints.insert(0, 1)
        elif a.name == "output_padding":
            a.ints.insert(0, 0)
        elif a.name == "pads":
            left, right = a.ints
            del a.ints[:]
            a.ints.extend([0, left, 0, right])
del graph.input[:], graph.output[:], graph.value_info[:]
graph.input.append(helper.make_tensor_value_info("z", TensorProto.FLOAT, [1, 192, 1, FRAMES]))
graph.output.append(helper.make_tensor_value_info("y", TensorProto.FLOAT, [1, 1, 1, FRAMES * HOP]))
onnx.save(shape_inference.infer_shapes(model), str(folder / "sound-fixed.onnx"))

# Check with planned speech: windows of the new model against the old one in one go.
load = lambda name: ort.InferenceSession(str(folder / name), providers=["CPUExecutionProvider"])
plan, old, new = load("plan.onnx"), load("sound.onnx"), load("sound-fixed.onnx")
lines = (folder / "tokens.txt").read_text(encoding="utf-8").splitlines()
letters = [int(line.rsplit(" ", 1)[1]) for line in lines if "\u1780" <= line[0] <= "\u17a2"]
rng = np.random.default_rng(0)
for count in (40, 70):
    x = np.zeros((1, 2 * count + 1), np.int64)
    x[0, 1::2] = rng.choice(letters, count)
    z = plan.run(None, {"x": x, "x_lengths": np.array([x.shape[1]]), "scales": np.array([0.667, 1, 0.8], "f")})[0]
    frames = z.shape[2]
    whole = old.run(None, {"z": z})[0].reshape(-1)
    parts, at = [], 0
    while at < frames:
        a = min(max(at - OVERLAP, 0), frames - FRAMES)
        end = frames if a + FRAMES >= frames else a + FRAMES - OVERLAP
        sound = new.run(None, {"z": z[:, :, None, a:a + FRAMES]})[0].reshape(-1)
        parts.append(sound[(at - a) * HOP:(end - a) * HOP])
        at = end
    noise = np.concatenate(parts) - whole
    db = 10 * np.log10((whole ** 2).mean() / (noise ** 2).mean())
    print(f"{frames} frames: the difference is {db:.0f} dB below the speech")
    assert len(noise) == frames * HOP and db > 50
