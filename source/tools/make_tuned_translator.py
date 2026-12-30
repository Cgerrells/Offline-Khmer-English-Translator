"""Puts fine-tuned NLLB weights into the tablet's quantized translator files.

Usage: make_tuned_translator.py <original hf dir> <tuned hf dir> <tablet nllb dir> <out dir>
Every weight in the tablet files is found by comparing it with the original
model, then replaced by the tuned one. Embeddings were frozen, so the word
lists stay as they are.
"""
import sys
from pathlib import Path
import numpy as np, onnx, torch
from onnx import numpy_helper as N
from safetensors.torch import load_file
old_dir, new_dir, tab, out = map(Path, sys.argv[1:5]); out.mkdir(parents=True, exist_ok=True)
old = torch.load(old_dir / 'pytorch_model.bin', map_location='cpu', weights_only=True); new = load_file(str(new_dir / 'model.safetensors'))
old = {k: v.float().numpy() for k, v in old.items() if '.layers.' in k or 'layer_norm' in k or 'layernorm' in k}
new = {k: v.float().numpy() for k, v in new.items() if k in old}
assert set(new) == set(old), set(old) ^ set(new)
sig = lambda a: (a - a.mean()).ravel()[:200000:7] / (np.linalg.norm((a - a.mean()).ravel()[:200000:7]) + 1e-12)
for f, part in (('encoder_model_quantized.onnx', 'model.encoder.'), ('decoder_kv.onnx', 'model.decoder.')):
    m = onnx.load(str(tab / f)); I = {i.name: i for i in m.graph.initializer}; used = set(); tops = set()
    plain = {k: v for k, v in old.items() if k.startswith(part) and v.ndim == 1}
    mats = [(k, t, v.T if t else v, sig(v.T if t else v)) for k, v in old.items() if k.startswith(part) and v.ndim == 2 for t in (True, False)]
    for name, init in list(I.items()):
        a = N.to_array(init)
        if a.dtype == np.float32 and a.ndim == 1 and a.size >= 1024:
            hit = [k for k, v in plain.items() if v.shape == a.shape and np.allclose(v, a, atol=1e-5)]
            if len(hit) != 1: continue  # a scale, or a position table
            init.CopyFrom(N.from_array(new[hit[0]].astype('f4'), name)); used.add(hit[0])
        elif name.endswith('_quantized') and a.dtype in (np.int8, np.uint8) and a.ndim == 2 and max(a.shape) <= 4096:
            base = name[:-len('_quantized')]; sc, zp = I[base + '_scale'], I[base + '_zero_point']; z = N.to_array(zp); s0 = N.to_array(sc)
            assert not z.any(), (name, 'only symmetric weights are handled')  # one scale per output column, or one in all
            s = sig(a.astype('f4') * s0); best = max((x for x in mats if x[2].shape == a.shape), key=lambda x: float(s @ x[3])); c = float(s @ best[3])
            assert c > .98, (name, best[0], c)
            w = new[best[0]]; w = w.T if best[1] else w; top = int(np.abs(a.astype('i4')).max()); tops.add(top)
            S = np.maximum(np.abs(w).max(0) if s0.size > 1 else np.abs(w).max(), 1e-8) / top; Z = 0; q = np.clip(np.rint(w / S), -top, top)
            init.CopyFrom(N.from_array(q.astype(a.dtype), name)); sc.CopyFrom(N.from_array(np.broadcast_to(np.asarray(S, s0.dtype), s0.shape).copy(), sc.name)); zp.CopyFrom(N.from_array(np.full(z.shape, Z, z.dtype), zp.name)); used.add(best[0])
    missing = [k for k in old if k.startswith(part) and k not in used]
    print(f, 'replaced', len(used), 'missing', missing[:8], len(missing), 'largest steps', tops); assert not missing
    onnx.save(m, str(out / f))
