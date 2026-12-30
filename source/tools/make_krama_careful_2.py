# Careful search for Krama, part 2 of 2: masks the marker words and picks the 8 likeliest (first half),
# packs the numbers for the app (second half), and adds the 'hidden' output to the listener (last part).
import onnx,numpy as np; from onnx import helper as h,numpy_helper as nh,TensorProto as TP; O='/home/you/khmer-hear/train/dec/'
g=onnx.load(O+'step.int8.onnx'); G=g.graph; I=lambda n,a:G.initializer.append(nh.from_array(np.asarray(a),'kc_'+n)); N=lambda op,i,o,**a:h.make_node(op,i,o,name='kc_'+o[0],**a)
m=np.zeros((1,4096),'f4'); m[0,[0,2,4095]]=-1e9; I('mask',m); I('k',np.int64([8])); I('one',np.int64([1]))
G.node.extend([N('Add',['logp','kc_mask'],['kc_a']),N('LogSoftmax',['kc_a'],['kc_l'],axis=-1),N('TopK',['kc_l','kc_k'],['top','ids'],axis=-1),N('Gather',['kc_l','kc_one'],['eos'],axis=1)])
keep=[o for o in G.output if o.name=='present']; del G.output[:]; G.output.extend(keep+[h.make_tensor_value_info('top',TP.FLOAT,['b',8]),h.make_tensor_value_info('ids',TP.INT64,['b',8]),h.make_tensor_value_info('eos',TP.FLOAT,['b',1])]); onnx.checker.check_model(g); onnx.save(g,O+'careful-step.onnx')
import shutil; shutil.copy(O+'init.int8.onnx',O+'careful-start.onnx')
# One small number list in, one out, so the app talks to the model as little as possible
import onnx,numpy as np; from onnx import helper as h,numpy_helper as nh,TensorProto as TP; N=lambda op,i,o,**a:h.make_node(op,i,o,name='kd_'+o[0],**a)
g=onnx.load('careful/careful-step.onnx'); G=g.graph; I=lambda n,a:G.initializer.append(nh.from_array(np.asarray(a),'kd_'+n))
I('s11',np.int64([1,1])); I('z',np.int64([0])); I('o',np.int64([1])); I('m1',np.int64([-1])); past,cross=[next(i for i in G.input if i.name==n) for n in('past','cross')]
pre=[N('Gather',['at','kd_z'],['kd_t'],axis=0),N('Reshape',['kd_t','kd_s11'],['tok']),N('Gather',['at','kd_o'],['pos'],axis=0)]; old=list(G.node); del G.node[:]; G.node.extend(pre+old+[N('Cast',['ids'],['kd_f'],to=TP.FLOAT),N('Concat',['top','kd_f','eos'],['kd_n'],axis=1),N('Reshape',['kd_n','kd_m1'],['next'])])
del G.input[:]; G.input.extend([h.make_tensor_value_info('at',TP.INT64,[2]),past,cross]); pr=next(o for o in G.output if o.name=='present'); del G.output[:]; G.output.extend([h.make_tensor_value_info('next',TP.FLOAT,[17]),pr]); onnx.checker.check_model(g); onnx.save(g,'careful/new/careful-step.onnx')
g=onnx.load('careful/careful-start.onnx'); G=g.graph; G.initializer.append(nh.from_array(np.zeros((6,1,8,0,64),'f4'),'kd_e')); G.node.append(N('Identity',['kd_e'],['past'])); G.output.append(h.make_tensor_value_info('past',TP.FLOAT,[6,1,8,0,64])); onnx.checker.check_model(g); onnx.save(g,'careful/new/careful-start.onnx')
import onnx; from onnx import helper as h,TensorProto as TP
m=onnx.load('shared-weights/krama/encoder.int8.onnx',load_external_data=False); g=m.graph
g.node.append(h.make_node('Identity',['/reader/layers.5/Mul_5_output_0'],['hidden'],name='kc_hidden')); g.output.append(h.make_tensor_value_info('hidden',TP.FLOAT,[1,'f',512])); onnx.save(m,'careful/new/encoder.int8.onnx')
