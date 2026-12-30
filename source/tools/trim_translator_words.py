"""Keep only the Khmer and English word pieces of the NLLB translator, stored once.

The word table holds 256,206 pieces for 200 languages, and the pieces the app may write are stored
again for English and for Khmer. The app only ever reads and writes Khmer and English, so this keeps
those pieces once, ordered so that the English and the Khmer part are each one block of it:
    [English only | both | Khmer only]
Piece numbers outside the model stay the same: a small table inside turns them into rows. Pieces that
are dropped count as "unknown". The kept numbers do not change.

Usage: python trim_translator_words.py IN_FOLDER OUT_FOLDER   (after make_shared_weights.py)
"""
import hashlib, json, os, re, sys
import numpy as np, onnx
from onnx import TensorProto, helper, numpy_helper as nh

IN, OUT = sys.argv[1], sys.argv[2]
PAGE, SMALL, UNKNOWN = 4096, 65536, 3
KEEP = [0, 1, 2, 3, 256047, 256092]  # special pieces, English and Khmer language marks
ENC, DEC = 'encoder_model_quantized.onnx', 'decoder_kv.onnx'
TABLE = {ENC: 'embed_tokens.weight_quantized', DEC: 'model.shared.weight_merged_0_quantized'}
os.makedirs(OUT, exist_ok=True)
models = {f: onnx.load(os.path.join(IN, f)) for f in (ENC, DEC)}


def tensors(m):
    return {t.name: t for t in m.graph.initializer}


dec = tensors(models[DEC])
table = nh.to_array(dec[TABLE[DEC]])
assert np.array_equal(table, nh.to_array(tensors(models[ENC])[TABLE[ENC]]))
en, kh = nh.to_array(dec['ids_en']), nh.to_array(dec['ids_kh'])
both = np.intersect1d(en, kh)
en_only = np.setdiff1d(en, kh)
kh_only = np.setdiff1d(kh, en)
# Single accented letters, signs and currencies, in case a name or a price has one.
vocab = json.load(open(os.path.join(IN, 'tokenizer.json'), encoding='utf-8'))['model']['vocab']
signs = [i for t, i in vocab.items() if re.fullmatch('\u2581?[\u00a0-\u024f\u2000-\u206f\u20a0-\u20bf]', t)]
extra = np.setdiff1d(KEEP + signs, np.union1d(en, kh))
# Both blocks must start on a page of their own (4 rows). Unknown rows go in front; copies of an
# English piece go before the shared part, where they change nothing.
front = np.concatenate([extra, np.full(-len(extra) % 4, UNKNOWN)])
en_only = np.concatenate([en_only, np.full(-len(en_only) % 4, en_only[0])])
rows = np.concatenate([front, en_only, both, kh_only]).astype(np.int64)
en_at, kh_at = len(front), len(front) + len(en_only)
ids_en, ids_kh = rows[en_at:kh_at + len(both)], rows[kh_at:]
assert set(ids_en) == set(en) and set(ids_kh) == set(kh)
small = table[rows]
to_row = np.full(len(table), int(np.where(rows == UNKNOWN)[0][0]), np.int32)
to_row[rows[::-1]] = np.arange(len(rows), dtype=np.int32)[::-1]
print(f'{len(table)} pieces -> {len(set(rows))}; English {len(en)}, Khmer {len(kh)}')

blob, places = bytearray(), {}


def place(data):
    key = hashlib.sha256(data).digest()
    if key not in places:
        blob.extend(b'\0' * (-len(blob) % PAGE))
        places[key] = len(blob)
        blob.extend(data)
    return places[key]


base = place(small.tobytes())


def external(t, offset, length):
    t.ClearField('raw_data')
    del t.external_data[:]
    t.data_location = TensorProto.EXTERNAL
    for k, v in (('location', 'weights.bin'), ('offset', offset), ('length', length)):
        e = t.external_data.add()
        e.key, e.value = k, str(v)


def swap(t, array):
    t.CopyFrom(nh.from_array(array, t.name))


def edit(graph, name):
    """Turns every look-up in the table into: number -> row -> look-up."""
    nodes = []
    for n in graph.node:
        for a in n.attribute:
            if a.HasField('g'):
                edit(a.g, name)
        if n.op_type == 'Gather' and n.input[0] == name:
            row = n.output[0] + '_row'
            nodes.append(helper.make_node('Gather', ['piece_to_row', n.input[1]], [row]))
            n.input[1] = row
        nodes.append(n)
    del graph.node[:]
    graph.node.extend(nodes)


for f, m in models.items():
    edit(m.graph, TABLE[f])
    for t in m.graph.initializer:
        if t.name == TABLE[f]:
            t.dims[0] = len(rows)
            external(t, base, small.nbytes)
        elif t.name == 'head_en':
            t.dims[0] = len(ids_en)
            external(t, base + en_at * 1024, len(ids_en) * 1024)
        elif t.name == 'head_kh':
            t.dims[0] = len(ids_kh)
            external(t, base + kh_at * 1024, len(ids_kh) * 1024)
        elif t.name in ('ids_en', 'ids_kh'):
            swap(t, ids_en if t.name == 'ids_en' else ids_kh)
        else:
            raw = nh.to_array(t).tobytes()
            if len(raw) >= SMALL:
                external(t, place(raw), len(raw))
    m.graph.initializer.append(nh.from_array(to_row, 'piece_to_row'))
    onnx.save(m, os.path.join(OUT, f))
with open(os.path.join(OUT, 'weights.bin'), 'wb') as f:
    f.write(blob)
print(f'weights.bin {len(blob) / 1e6:.0f} MB')
