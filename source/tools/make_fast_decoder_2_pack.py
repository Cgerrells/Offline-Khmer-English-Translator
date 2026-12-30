from pathlib import Path
import numpy as np, onnx
from onnx import helper as H, numpy_helper as N, TensorProto as T
R=Path(r"C:\Users\you\khmer-ondevice-tools\nllb-short")
m=onnx.load(str(R/'decoder.onnx')); g=m.graph
pre=[];post=[]
g.initializer.extend([N.from_array(np.array([0]),'ax0')])
for kind,name in(('decoder','self'),('encoder','cross')):
    P=[f'past_key_values.{i}.{kind}.{k}' for i in range(12) for k in('key','value')]; Q=[p.replace('past_key_values','present') for p in P]
    for x in [x for x in g.input if x.name in P]: g.input.remove(x)
    for x in [x for x in g.output if x.name in Q]: g.output.remove(x)
    g.input.append(H.make_tensor_value_info('past_'+name,T.FLOAT,[24,16,None,64])); g.output.append(H.make_tensor_value_info('present_'+name,T.FLOAT,None))
    pre.append(H.make_node('Split',['past_'+name],P,axis=0,split=[1]*24)); post.append(H.make_node('Concat',Q,['present_'+name],axis=0))
n=pre+list(g.node)+post; del g.node[:]; g.node.extend(n)
onnx.save(m,str(R/'decoder_packed.onnx'))
