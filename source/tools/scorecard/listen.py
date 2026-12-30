# Scorecard part 1: what the app hears. usage: listen.py part parts. Uses the app's rules on the PC.
import sys,os,io,json,re,random,time,collections; import numpy as np,soundfile as sf,onnxruntime as ort,sherpa_onnx,pyarrow.parquet as pq
from scipy.signal import fftconvolve
import fuse_v2 as F; b=open('../pc/bench.py',encoding='utf-8').read(); exec('def far('+b.split('def far(')[1].split("def dist(")[0]); dist=F.dist; cl=F.cl
H=os.path.expanduser('~/khmer-models/'); o=ort.SessionOptions(); o.intra_op_num_threads=4; o.log_severity_level=3
S=ort.InferenceSession(H+'sota/encoder.int8.onnx',o,providers=['CPUExecutionProvider']); K=ort.InferenceSession(H+'krama/encoder.int8.onnx',o,providers=['CPUExecutionProvider'])
import glob; EX=sherpa_onnx.SpeakerEmbeddingExtractor(sherpa_onnx.SpeakerEmbeddingExtractorConfig(model=glob.glob(H+'speaker/*campplus*.onnx')[0],num_threads=2))
def emb(a): s=EX.create_stream(); s.accept_waveform(16000,a); s.input_finished(); e=np.array(EX.compute(s)); return e/np.linalg.norm(e)
def hear(a):
    ls=S.run(['ctc_logp'],{'wav':a[None]})[0][0].astype('f8'); ids,p,lk=K.run(['ids','probs','logp'],{'wav':a[None]}); lk=lk.astype('f8')
    x,cx=F.greedy(ls,F.V,4,set(range(5))); y=[];c=[];pr=-1
    for i,q in zip(ids[0],p[0]):
        if i!=pr and i not in(0,1,2,4095): y.append(F.K[i]); c.append(q)
        elif i==pr and c and i not in(0,1,2,4095): c[-1]=max(c[-1],q)
        pr=i
    y=cl(''.join(y)); cy=float(np.mean(c)) if c else 1.
    if not x: return None
    if cx<.4: return None
    d=dist(x,y)/max(len(x),len(y),1)
    if d+1-cy>.43: return ''            # shown as (Unclear)
    if not y: return x
    F.STARTS=(1 if F.score(ls,F.SP,y)*.45+F.score(lk,F.KP,y)*.55>F.score(ls,F.SP,x)*.45+F.score(lk,F.KP,x)*.55 else 0,)
    return F.fuse(ls,lk,x,y,.45)[0]
def split(a):
    n=len(a)
    if n<64000: return [(0,n)]
    E={s:emb(a[s:s+32000]) for s in range(0,n-32000+1,8000)}
    def rng(s,e):
        t0=-(-(s+32000)//8000)*8000; B=[t for t in range(t0,e-32000+1,8000) if t-s>=40000 and e-t>=40000 and t-32000 in E and t in E]
        if not B: return [(s,e)]
        q,t=min((float(E[t-32000]@E[t]),t) for t in B)
        if q>=.25: return [(s,e)]
        c=min(range(max(0,t-6400),min(n-480,t+6400)-480+1,480),key=lambda i:float((a[i:i+480]**2).sum())); return rng(s,c)+rng(c,e)
    return rng(0,n)
if __name__=='__main__':
    k,n=int(sys.argv[1]),int(sys.argv[2]); X=json.load(open('items.json',encoding='utf-8')); au={s:pq.read_table(f'../ddd/{s}.parquet',columns=['audio']).column('audio') for s in('00009','00026')}
    def wav(q): a,sr=sf.read(io.BytesIO(au[q['s']][q['i']].as_py()['bytes']),dtype='float32'); return a/np.abs(a).max()*.5
    P={'close':(20,.25),'room':(12,.5),'far room':(6,.6)}; out=[]; t0=time.time()
    for j,q in list(enumerate(X['one']))[k::n]:
        a=far(wav(q),j,*P[q['d']]); h=hear(a); out.append(dict(kind='one',**q,heard=h,err=None if not h else dist(cl(q['km']),h)/len(cl(q['km'])),e=emb(a).round(4).tolist()))
    for j,q in list(enumerate(X['two']))[k::n]:
        a,c=wav(q['a']),wav(q['b']); s=int(len(a)*(1-q['ov'])); y=np.zeros(max(len(a),s+len(c)),'f4'); y[:len(a)]+=a; y[s:s+len(c)]+=c; y=far(y,j,20,.25); out.append(dict(kind='two',**q,heard=[hear(y[u:v].copy()) for u,v in split(y) if v-u>1600]))
    json.dump(out,open(f'heard_{k}.json','w',encoding='utf-8'),ensure_ascii=False); print(k,len(out),round(time.time()-t0))
