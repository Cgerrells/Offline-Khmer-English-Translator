# Careful search for Krama, part 1 of 2: its 3-layer decoder as two small int8 files (start, step). Runs where the original PyTorch model is.
import sys,os,time; H='/home/you/khmer-hear/'; sys.path[:0]=[H+'krama-pt']; os.environ['CUDA_VISIBLE_DEVICES']=''
import torch,numpy as np,krama_asr as KA,torch.nn.functional as F
m,tok=KA.load_model(H+'krama-pt','cpu'); d=m.decoder; O=H+'train/dec/'; os.makedirs(O,exist_ok=True); print('heads',d.layers[0].self_attn.n_heads if hasattr(d.layers[0].self_attn,'n_heads') else '?','max',d.max_seq_len,'params',sum(p.numel() for p in d.parameters())/1e6)
class Init(torch.nn.Module):
    def __init__(s): super().__init__(); s.d=d
    def forward(s,h): # [1,T,512] -> [6,1,heads,T,hd]
        o=[]
        for l in s.d.layers: c=l.cross_attn; o+=[c._split_heads(c.k_proj(h)),c._split_heads(c.v_proj(h))]
        return torch.stack(o)
class Step(torch.nn.Module):
    def __init__(s): super().__init__(); s.d=d
    def forward(s,tok,pos,past,cross): # tok [b,1], past [6,b,h,t,hd]
        D=s.d; x=D.embed_tokens(tok)*D.emb_scale+D.pos_embed[0][pos][None]; b=tok.shape[0]; N=[]
        for i,l in enumerate(D.layers):
            h=l.norm1(x); a=l.self_attn; q=a._split_heads(a.q_proj(h)); k=torch.cat([past[2*i],a._split_heads(a.k_proj(h))],2); v=torch.cat([past[2*i+1],a._split_heads(a.v_proj(h))],2); N+=[k,v]
            x=x+a.out_proj((F.softmax((q@k.transpose(-2,-1))*a.scale,-1)@v).transpose(1,2).reshape(b,1,a.d_model))
            h=l.norm_cross(x); c=l.cross_attn; q=c._split_heads(c.q_proj(h)); x=x+c.out_proj((F.softmax((q@cross[2*i].transpose(-2,-1))*c.scale,-1)@cross[2*i+1]).transpose(1,2).reshape(b,1,c.d_model)); x=x+l.ffn(l.norm2(x))
        return F.log_softmax(D.lm_head(D.final_norm(x))[:,0],-1),torch.stack(N)
I,S=Init().eval(),Step().eval(); h=torch.randn(1,200,512); cr=I(h); nh,hd=cr.shape[2],cr.shape[4]; p=torch.zeros(6,2,nh,3,hd)
with torch.no_grad():
    torch.onnx.export(I,(h,),O+'init.onnx',input_names=['hidden'],output_names=['cross'],dynamic_axes={'hidden':{1:'t'},'cross':{3:'t'}},opset_version=17,dynamo=False)
    torch.onnx.export(S,(torch.tensor([[5],[6]]),torch.tensor([3]),p,cr),O+'step.onnx',input_names=['tok','pos','past','cross'],output_names=['logp','present'],dynamic_axes={'tok':{0:'b'},'past':{1:'b',3:'n'},'cross':{3:'t'},'logp':{0:'b'},'present':{1:'b',3:'n1'}},opset_version=17,dynamo=False)
from onnxruntime.quantization import quantize_dynamic,QuantType
for f in('init','step'): quantize_dynamic(O+f+'.onnx',O+f+'.int8.onnx',weight_type=QuantType.QInt8,op_types_to_quantize=['MatMul','Gemm'],extra_options=dict(MatMulConstBOnly=True))
import onnxruntime as ort; A,B=[ort.InferenceSession(O+f+'.int8.onnx',providers=['CPUExecutionProvider']) for f in('init','step')]; A0,B0=[ort.InferenceSession(O+f+'.onnx',providers=['CPUExecutionProvider']) for f in('init','step')]
# same numbers as the original, step by step
s=[1,50,60,70,80]; q=torch.zeros(6,1,nh,0,hd).numpy(); q0=q.copy(); c=A.run(None,{'hidden':h.numpy()})[0]; c0=A0.run(None,{'hidden':h.numpy()})[0]; kv=None; ck=KA._precompute_cross_kv(d,h[0])
for i,t in enumerate(s):
    l,q=B.run(None,{'tok':np.array([[t]]),'pos':np.array([i]),'past':q,'cross':c}); l0,q0=B0.run(None,{'tok':np.array([[t]]),'pos':np.array([i]),'past':q0,'cross':c0}); g,kv=KA._decoder_step_cached(d,torch.tensor([[t]]),i,kv,ck); g=g.log_softmax(-1).numpy(); print(i,'float diff %.4f int8 diff %.3f same top %s'%(np.abs(g-l0).max(),np.abs(g-l).max(),g.argmax()==l.argmax()))
print(nh,hd,{f:round(os.path.getsize(O+f)/1e6,1) for f in sorted(os.listdir(O))})
