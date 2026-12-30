# One file for the tablet: 16 kHz sound in, token ids and how sure each is out.
import numpy as np, onnx, json, time; from onnx import helper as h, numpy_helper as nh, TensorProto as TP
import krama_onnx as kr
m,tok=kr.load_model('krama',num_threads=4,load_decoder=False); win,mel=m.window.astype('f8'),m.mel_filters.astype('f4')
g=onnx.load('krama/encoder.int8.onnx'); print([(x.domain,x.version) for x in g.opset_import],[ (o.name) for o in g.graph.output],win.shape,mel.shape)
n=np.arange(320); k=np.arange(257)[:,None]; w=2*np.pi*k*n/512
ker=np.concatenate([np.cos(w)*win,-np.sin(w)*win]).astype('f4')[:,None,:]
I=lambda n,a:g.graph.initializer.append(nh.from_array(np.asarray(a),'kt_'+n)); 
I('ker',ker); I('mel',mel); I('floor',np.float32(m.logmel_cfg['mel_floor'])); I('ax1',np.int64([1])); I('pads',np.int64([0,0,160,0,0,0])); I('split',np.int64([257,257])); I('one',np.int64([1])); I('m1',np.int64([-1])); I('zero',np.int64([0]))
N=lambda op,i,o,**a:h.make_node(op,i,o,name='kt_'+o[0],**a)
# The last frame needs one sample more than the kernel (frame_length + 1), so drop the final sample.
I('end',np.int64([-1])); I('ax2',np.int64([2]))
pre=[N('Unsqueeze',['wav','kt_ax1'],['kt_w3']),N('Slice',['kt_w3','kt_zero','kt_end','kt_ax2'],['kt_w2']),N('Pad',['kt_w2','kt_pads'],['kt_wp']),N('Conv',['kt_wp','kt_ker'],['kt_ri'],strides=[160]),N('Split',['kt_ri','kt_split'],['kt_re','kt_im'],axis=1),N('Mul',['kt_re','kt_re'],['kt_r2']),N('Mul',['kt_im','kt_im'],['kt_i2']),N('Add',['kt_r2','kt_i2'],['kt_pw']),N('Sqrt',['kt_pw'],['kt_mag']),N('Transpose',['kt_mag'],['kt_mt'],perm=[0,2,1]),N('MatMul',['kt_mt','kt_mel'],['kt_ml']),N('Add',['kt_ml','kt_floor'],['kt_mf']),N('Log',['kt_mf'],['input_features']),
 N('Shape',['input_features'],['kt_sh'],start=0,end=2),N('ConstantOfShape',['kt_sh'],['feature_mask'],value=h.make_tensor('v',TP.BOOL,[1],[True]))]
post=[N('Softmax',['logits'],['kt_p'],axis=-1),N('ArgMax',['logits'],['ids'],axis=-1,keepdims=0),N('ReduceMax',['kt_p'],['probs'],axes=[-1],keepdims=0)]
v=[x.version for x in g.opset_import if x.domain in('','ai.onnx')][0]
if v>=18: I('axm',np.int64([-1])); post[2]=N('ReduceMax',['kt_p','kt_axm'],['probs'],keepdims=0)
old=list(g.graph.node); del g.graph.node[:]; g.graph.node.extend(pre+old+post)
del g.graph.input[:]; g.graph.input.append(h.make_tensor_value_info('wav',TP.FLOAT,[1,'n']))
del g.graph.output[:]; g.graph.output.extend([h.make_tensor_value_info('ids',TP.INT64,[1,'t']),h.make_tensor_value_info('probs',TP.FLOAT,[1,'t'])])
onnx.save(g,'krama_tablet/raw.onnx')
import onnxruntime as ort
o=ort.SessionOptions(); o.intra_op_num_threads=4; o.graph_optimization_level=ort.GraphOptimizationLevel.ORT_ENABLE_BASIC; o.optimized_model_filepath='krama_tablet/encoder.onnx'; ort.InferenceSession('krama_tablet/raw.onnx',o,providers=['CPUExecutionProvider'])
json.dump(tok,open('krama_tablet/tokens.json','w',encoding='utf-8'),ensure_ascii=False)
o=ort.SessionOptions(); o.intra_op_num_threads=4; s=ort.InferenceSession('krama_tablet/encoder.onnx',o,providers=['CPUExecutionProvider']); sp=m.special_tokens['special_ids']
import soundfile as sf,glob
for f in sorted(glob.glob('../fleurs20/*.wav'))[:10]+sorted(glob.glob('../samples/**/*.wav',recursive=True))[:8]:
    a,sr=sf.read(f,dtype='float32'); a=a if a.ndim==1 else a.mean(1); assert sr==16000,(f,sr); a=a[:15*sr]
    t=time.time(); ids,p=s.run(None,{'wav':a[None]}); t=time.time()-t; out=[];prev=-1
    for i in ids[0]:
        if i!=prev and i not in sp: out.append(int(i))
        prev=i
    x=kr._decode_tokens(out,tok,sp); y=kr.transcribe(m,tok,a,mode='greedy'); print(f[-12:],x==y,round(t,2),round(float(p.min()),2),len(ids[0]))
