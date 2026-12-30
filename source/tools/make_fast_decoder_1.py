import json,re,sys
from pathlib import Path
import numpy as np, onnx
from onnx import helper as H, numpy_helper as N, TensorProto as T
R=Path(r"C:\Users\you\khmer-ondevice-tools")
v=json.load(open(R/'nllb/tokenizer.json',encoding='utf-8'))['model']['vocab']
P="!-/:-@\\[-`{-~\u2018-\u201d\u2013\u2014\u2026"
asc=[i for t,i in v.items() if re.fullmatch(f'[\u2581!-~{P}]+',t)]
kh=[i for t,i in v.items() if re.search('[\u1780-\u17ff\u200b]',t) or re.fullmatch(f'[\u2581 0-9{P}]+',t) or (re.fullmatch('\u2581?[A-Za-z]+',t) and (t.lstrip('\u2581')[0].isupper() or len(t.lstrip('\u2581'))<=3))]
en=sorted(set(asc)|{2}); kh=sorted(set(kh)|{2}); print('english',len(en),'khmer',len(kh))
m=onnx.load(str(R/'nllb-kv/decoder_kv_argmax.onnx')); g=m.graph
W=N.to_array([i for i in g.initializer if i.name=='model.shared.weight_merged_0_quantized'][0])
hid='/model/decoder/layer_norm/Add_1_output_0'
iff=[x for x in g.node if x.op_type=='If'][0]
for a in iff.attribute:
    b=a.g; drop=[x for x in b.node if x.output[0] in('model.shared.weight_transposed_quantized','model.shared.weight_transposed','logits')]
    assert len(drop)==3
    for x in drop:b.node.remove(x)
    b.output[0].CopyFrom(H.make_tensor_value_info(hid,T.FLOAT,None))
iff.output[0]='hidden'
for x in [x for x in g.node if x.name in('SliceLast','ArgMaxLast')]: g.node.remove(x)
g.input.append(H.make_tensor_value_info('to_khmer',T.BOOL,[1]))
g.initializer.extend([N.from_array(np.array([-1,1024,1])[1:],'h_shape'),N.from_array(np.array([-1]),'flat'),
  N.from_array(W[en],'head_en'),N.from_array(W[kh],'head_kh'),N.from_array(np.array(en),'ids_en'),N.from_array(np.array(kh),'ids_kh')])
def br(l): return H.make_graph([
  H.make_node('MatMulInteger',['head_'+l,'h_col','model.shared.weight_merged_0_zero_point','h_zp'],['s_'+l]),
  H.make_node('Reshape',['s_'+l,'flat'],['f_'+l]),H.make_node('ArgMax',['f_'+l],['a_'+l],axis=0,keepdims=1),
  H.make_node('Gather',['ids_'+l,'a_'+l],['n_'+l])],'b_'+l,[],[H.make_tensor_value_info('n_'+l,T.INT64,[1])])
g.node.extend([H.make_node('Slice',['hidden','ls','le','la'],['h_last']),
  H.make_node('DynamicQuantizeLinear',['h_last'],['h_q','h_scale','h_zp']),H.make_node('Reshape',['h_q','h_shape'],['h_col']),
  H.make_node('If',['to_khmer'],['next_ids'],then_branch=br('kh'),else_branch=br('en'))])
o=[x for x in g.output if x.name=='next_ids'][0]; o.CopyFrom(H.make_tensor_value_info('next_ids',T.INT64,[1]))
onnx.save(m,str(R/'nllb-short/decoder.onnx')); print((R/'nllb-short/decoder.onnx').stat().st_size/1e6,'MB')
