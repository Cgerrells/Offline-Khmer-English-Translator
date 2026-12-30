"""Prepares the Khmer voice for the app: turns the fixed speaking speed into an input,
writes tokens.txt, and cuts the model in two: plan.onnx works out a whole sentence
quickly, sound.onnx makes the sound and can run slice by slice (lib/tts/khmer_voice.dart).
Also checks that sliced sound equals whole sound. Voice: sengtha/khmer-tts-female-v2
(CC-BY-SA 4.0, trained on the DDD-Cambodia corpus).

python make_khmer_voice.py khmer_tts_v3.onnx tts_meta.json out_dir
"""
import json
import sys
from pathlib import Path

import numpy as np
import onnx
import onnxruntime as ort
from onnx import TensorProto, helper, numpy_helper
from onnx.utils import extract_model

source, meta_path, out = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])
out.mkdir(parents=True, exist_ok=True)
meta = json.loads(meta_path.read_text(encoding="utf-8"))
folded = out / "folded.onnx"
options = ort.SessionOptions()
options.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_BASIC
options.optimized_model_filepath = str(folded)
ort.InferenceSession(str(source), options, providers=["CPUExecutionProvider"])

model = onnx.load(str(folded))
graph = model.graph
values = {i.name: numpy_helper.to_array(i) for i in graph.initializer}
baked = [n for n, v in values.items() if v.size == 1 and v.dtype == np.float32 and abs(float(v.reshape(-1)[0]) - 1.15) < 1e-6]
uses = [(n.op_type, n.name, i) for n in graph.node for i, x in enumerate(n.input) if x in baked]
print("speed constant:", baked, uses)
assert len(baked) == 1 and len(uses) == 1

# scales = [noise, length, noise_w]; only length is used, on top of the baked 1.15.
graph.input.append(helper.make_tensor_value_info("scales", TensorProto.FLOAT, [3]))
graph.initializer.append(numpy_helper.from_array(np.array([1], np.int64), "scales_index"))
shape = values[baked[0]].shape
graph.initializer.append(numpy_helper.from_array(np.array(shape, np.int64), "speed_shape"))
new = [
    helper.make_node("Gather", ["scales", "scales_index"], ["length_1"], axis=0),
    helper.make_node("Reshape", ["length_1", "speed_shape"], ["length_scale"]),
    helper.make_node("Mul", ["length_scale", baked[0]], ["speed"]),
]
for node in graph.node:
    for i, name in enumerate(node.input):
        if name == baked[0]:
            node.input[i] = "speed"
nodes = new + list(graph.node)
del graph.node[:]
graph.node.extend(nodes)

# Cut in front of the sound decoder and give the cut a name.
cut = next(n for n in graph.node if n.name == "/waveform_decoder/conv_pre/Conv").input[0]
kept = [v for v in graph.value_info if v.name != cut]
del graph.value_info[:]
graph.value_info.extend(kept)
for node in graph.node:
    for names in (node.input, node.output):
        for i, name in enumerate(names):
            if name == cut:
                names[i] = "z"
graph.value_info.append(helper.make_tensor_value_info("z", TensorProto.FLOAT, [1, 192, "frames"]))
onnx.save(model, str(folded))
extract_model(str(folded), str(out / "plan.onnx"), ["x", "x_lengths", "scales"], ["z"])
extract_model(str(folded), str(out / "sound.onnx"), ["z"], ["y"])
folded.unlink()

seen = set()
lines = [f"{c} {i}" for i, c in enumerate(meta["vocab"]) if not (c in seen or seen.add(c))]
(out / "tokens.txt").write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")

# Check: slices with 12 frames of overlap must give the same sound.
sound = ort.InferenceSession(str(out / "sound.onnx"), providers=["CPUExecutionProvider"])
z = np.random.default_rng(0).normal(size=(1, 192, 300)).astype(np.float32)
make = lambda a, b: sound.run(None, {"z": z[:, :, a:b]})[0].reshape(-1)
whole, hop = make(0, 300), 256
parts = []
for start, end in ((0, 50), (50, 136), (136, 222), (222, 300)):
    a = max(0, start - 12)
    parts.append(make(a, min(300, end + 12))[(start - a) * hop:(end - a) * hop])
error = float(np.abs(np.concatenate(parts) - whole).max())
print("largest difference between sliced and whole sound:", error)
assert len(whole) == 300 * hop and error < 1e-3
