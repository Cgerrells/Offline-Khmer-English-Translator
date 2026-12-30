# Compare ways of combining the two listeners. usage: fuse.py part  -> res_part.json
import sys,json,os,re,pickle,difflib,time; import numpy as np
from numba import njit
P='../pc/'; b=open(P+'bench.py',encoding='utf-8').read(); exec('def dist('+b.split('def dist(')[1].split("nw=lambda")[0])
V=json.load(open(os.path.expanduser('~/khmer-models/sota/tokens.json'),encoding='utf-8')); K=json.load(open(P+'krama_tablet/tokens.json',encoding='utf-8'))
IG=set(' \u200b\u17d4\u17d5?!.,"\'()-\u00ab\u00bb\u201c\u201d')
cl=lambda t:''.join(c for c in t if c not in IG)
def prep(T,blank,special):
    D={}; sil=[blank]
    for i,t in enumerate(T):
        if i in special: continue
        c=cl(t)
        if c==t and c: D[c]=i
        elif not c: sil.append(i)
    return D,sil,max(map(len,D))
SP=prep(V,4,set(range(5))); KP=prep(K,0,{0,1,2,4095})
@njit(cache=True)
def fwdv(lp,sil,src,dst,tid,pre,n):  # sum over all spellings; edge list sorted by dst
    T=lp.shape[0]; E=len(src); NI=-1e30
    nb=np.full(E,NI); bl=np.full(n+1,NI); bl[0]=0.0
    def la(a,b):
        if a<b: a,b=b,a
        return a
    tot=np.full(n+1,NI)
    for t in range(T):
        tot[:]=bl
        for e in range(E): tot[dst[e]]=la(tot[dst[e]],nb[e])
        new=np.full(E,NI)
        for e in range(E):
            v=tot[src[e]]
            if pre[e]>=0:  # same token twice in a row needs a blank between
                v=bl[src[e]]
                for g in range(E):
                    if dst[g]==src[e] and tid[g]!=tid[e]: v=la(v,nb[g])
            new[e]=la(nb[e],v)+lp[t,tid[e]]
        for j in range(n+1): bl[j]=tot[j]+sil[t]
        nb=new
    r=bl[n]
    for e in range(E):
        if dst[e]==n: r=la(r,nb[e])
    return r
def score(lp,Q,s):
    D,sil,mx=Q; src=[];dst=[];tid=[]
    for j in range(1,len(s)+1):
        for i in range(max(0,j-mx),j):
            q=D.get(s[i:j])
            if q is not None: src.append(i);dst.append(j);tid.append(q)
    at={(d,q):e for e,(d,q) in enumerate(zip(dst,tid))}; pre=np.array([at.get((s_,q),-1) for s_,q in zip(src,tid)],'i8')
    si=lp[:,sil].max(1); keep=si<-.005; base=si[~keep].sum(); lp=lp[keep]; si=si[keep]
    return base+fwdv(lp,si,np.array(src,'i8'),np.array(dst,'i8'),np.array(tid,'i8'),pre,len(s)) if src else -1e9
def greedy(lp,T,blank,special):
    a=lp.argmax(-1); out=[];c=[];p=-1
    for i,q in zip(a,np.exp(lp.max(-1))):
        if i!=blank:
            if i!=p: out.append(int(i)); c.append(q)
            else: c[-1]=max(c[-1],q)
        p=i
    return cl(''.join(T[i] for i in out if i not in special)),float(np.mean(c)) if c else 1.
def clusters(s): return re.findall(r'[\u1780-\u17b3](?:\u17d2[\u1780-\u17b3]|[\u17b4-\u17d1\u17d3])*|.',s)
def align(A,B):  # Levenshtein backtrace; runs of changes become one op
    n,m=len(A),len(B); D=[[0]*(m+1) for _ in range(n+1)]
    for i in range(n+1): D[i][0]=i
    for j in range(m+1): D[0][j]=j
    for i in range(1,n+1):
        for j in range(1,m+1): D[i][j]=min(D[i-1][j-1]+(A[i-1]!=B[j-1]),D[i-1][j]+1,D[i][j-1]+1)
    i,j=n,m; E=[]
    while i or j:
        if i and j and D[i][j]==D[i-1][j-1]+(A[i-1]!=B[j-1]): i-=1;j-=1;E.append((A[i]==B[j],i,i+1,j,j+1))
        elif i and D[i][j]==D[i-1][j]+1: i-=1;E.append((False,i,i+1,j,j))
        else: j-=1;E.append((False,i,i,j,j+1))
    O=[]
    for q,a,b,c,d in E[::-1]:
        t='equal' if q else 'change'
        if O and O[-1][0]==t: O[-1]=(t,O[-1][1],b,O[-1][3],d)
        else: O.append((t,a,b,c,d))
    return O
def fuse(ls,lk,a,b,w,lm=None):
    A,B=clusters(a),clusters(b); ops=align(A,B)
    def total(s): return score(ls,SP,s)*w+score(lk,KP,s)*(1-w)+(lm(s) if lm else 0)
    pick=lambda ch:''.join(''.join(B[o[3]:o[4]]) if c and o[0]!='equal' else ''.join(A[o[1]:o[2]]) for o,c in zip(ops,ch))
    best=None
    for st in STARTS:
        ch=[st]*len(ops); sc=total(pick(ch)); 
        for _ in range(2):
            ok=False
            for i,o in enumerate(ops):
                if o[0]=='equal': continue
                ch[i]^=1; z=total(pick(ch))
                if z>sc: sc=z; ok=True
                else: ch[i]^=1
            if not ok: break
        if best is None or sc>best[0]: best=(sc,pick(ch))
    return best[1],best[0]
FX=[]; os.makedirs('fx',exist_ok=True)
if __name__=='__main__':
    k=int(sys.argv[1]); R=pickle.load(open(f'lp_{k}.pkl','rb')); out=[]; t0=time.time()
    for g,name,i,ref,e,dur,ls,lk in R:
        if time.time()-t0>100: break
        ls=ls.astype('f8'); lk=lk.astype('f8'); a,ca=greedy(ls,V,4,set(range(5))); b_,cb=greedy(lk,K,0,{0,1,2,4095}); d=dict(sota=a,krama=b_)
        a0,b0=a,b_; STARTS=(1 if score(ls,SP,b_)*.45+score(lk,KP,b_)*.55>score(ls,SP,a)*.45+score(lk,KP,a)*.55 else 0,); f,sc=fuse(ls,lk,a,b_,.45); d['fused']=f
        d['one']=d['fused']
        d['pick']=b_ if cb>ca else a; n=max(len(f),1); sa,sb=score(ls,SP,f)/n,score(lk,KP,f)/n; ma,mb=ls.max(1).sum()/n,lk.max(1).sum()/n
        if k==0 and len(FX)<16 and f not in(a,b_) and g=='spoken':
            q=len(FX); kk=lk[:,0]<-.005; ss=ls[:,4]<-.005; ls[ss].astype('f4').tofile(f'fx/{q}.sota.f32'); lk[kk].astype('f4').tofile(f'fx/{q}.krama.f32'); FX.append(dict(sotaFrames=int(ss.sum()),kramaFrames=int(kk.sum()),sota=a,krama=b_,expected=f))
        out.append(dict(g=g,c=name,i=i,ref=cl(ref),rawref=ref,en=e,dur=dur,ca=ca,cb=cb,sa=float(sa),sb=float(sb),ma=float(ma),mb=float(mb),h=d))
    if k==0: json.dump(FX,open('fx/cases.json','w'))
    json.dump(out,open(f'resv_{k}.json','w',encoding='utf-8'),ensure_ascii=False); print(k,len(out),round(time.time()-t0))
