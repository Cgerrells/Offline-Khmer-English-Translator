# Fine-tune NLLB-600M on everyday Khmer<->English. Usage: train.py <minutes> <min match score> [eval-only]
import json,random,re,sys,time,math,os,torch; from transformers import AutoTokenizer,AutoModelForSeq2SeqLM
sys.stdout.reconfigure(encoding='utf-8'); MIN,TH=float(sys.argv[1]),float(sys.argv[2]); EV='eval-only' in sys.argv; rng=random.Random(7)
R=[json.loads(l) for l in open('scored.jsonl',encoding='utf-8')]
verse=re.compile(r"^\W*\d+[ :.]|\b(Father|Son|Spirit|temple|king of|servants?|thus|LORD|O )\b")
junk=re.compile(r"[:»/&*%$+~]|\d{3,}|\b(price|product|manufactur\w*|supplier\w*|factory|wholesale|download|click|software|Shanghai|Co|Ltd|MOQ|machines?)\b",re.I)
for l in open('scored2.jsonl',encoding='utf-8'):
    r=json.loads(l)
    if r[0]=='NLLB' and r[1]>=.78 and not verse.search(r[2]): R.append(r)
    elif r[0]=='CCAligned' and r[1]>=.86 and not junk.search(r[2]) and len(r[2].split())>=4: R.append(r)
SPK=[['ddd',1,re.sub(r'\s+',' ',r['en_translate']).strip(),re.sub(r'\s+',' ',r['transcript'].replace('\u200b','')).strip()] for r in json.load(open('ddd.json',encoding='utf-8')) if r['en_translate'] and r['transcript'] and len(r['transcript'])<240]
R+=SPK+[x[:] for x in SPK]  # real speech twice
nk=lambda t:re.sub(r'[\s\u200b\u17d4\u17d5?!.,"\'()\-…«»“”]','',t); ne=lambda t:re.sub(r'[^a-z0-9]','',t.lower())
sub=[r for r in R if r[0]=='OpenSubtitles' and r[1]>=.75 and 15<=len(r[2])<=120]; rng.shuffle(sub); seen=set(); T1=[]
for r in sub:
    if ne(r[2]) not in seen: seen.add(ne(r[2])); T1.append(r)
    if len(T1)==400: break
T2=[r for r in R if r[0]=='Tatoeba'][:300]; TE={'subtitles':T1,'tatoeba':T2}
F=[]
for i in range(20): F.append(['fleurs',1,open(f'../fleurs20/{i}.en.txt',encoding='utf-8').read().strip(),open(f'../fleurs20/{i}.km.txt',encoding='utf-8').read().strip()])
TE['fleurs']=F; be={ne(r[2]) for t in TE.values() for r in t}; bk={nk(r[3]) for t in TE.values() for r in t}
TR=[r for r in R if r[0]!='Tatoeba' and r[1]>=TH and ne(r[2]) not in be and nk(r[3]) not in bk]
c={}; keep=[]
for r in TR: # very common lines ("Yes.") at most 5 times
    k=ne(r[2]); c[k]=c.get(k,0)+1
    if c[k]<=5: keep.append(r)
TE['spoken']=[['ddd',1,r['en'],r['rawref']] for f in (0,1) for r in json.load(open(f'../fuse/res_{f}.json',encoding='utf-8')) if r['g']=='spoken' and r['c']=='far']; sb={nk(r[3]) for r in TE['spoken']}; keep=[r for r in keep if nk(r[3]) not in sb]; TR=keep; print('train pairs',len(TR),{k:len(v) for k,v in TE.items()},flush=True)
import collections; print(collections.Counter(r[0] for r in TR),flush=True)
src='out2' if EV else 'out'
tk=AutoTokenizer.from_pretrained('nllb'); m=AutoModelForSeq2SeqLM.from_pretrained(src,torch_dtype=torch.float32).cuda()
EN,KM=(tk.convert_tokens_to_ids(x) for x in('eng_Latn','khm_Khmr')); pad=tk.pad_token_id; eos=tk.eos_token_id
def ids(t,l,n=128): return [l]+tk(t,add_special_tokens=False,truncation=True,max_length=n)['input_ids']+[eos]
def heard(k): return re.sub(r'\s+','',re.sub(r'[\u17d4\u17d5?!.,"“”…]','',k))   # as the listeners write it
def chrf(h,r,n=6,b=2):
    from collections import Counter; h,r=h.replace(' ',''),r.replace(' ',''); P=Q=0;c=0
    for i in range(1,n+1):
        a,d=Counter(h[j:j+i] for j in range(len(h)-i+1)),Counter(r[j:j+i] for j in range(len(r)-i+1))
        if not a or not d: continue
        o=sum((a&d).values()); P+=o/sum(a.values()); Q+=o/sum(d.values()); c+=1
    if not c: return 0
    P/=c;Q/=c; return 0 if P+Q==0 else 100*(1+b*b)*P*Q/(b*b*P+Q)
def padd(X,v): n=max(map(len,X)); return torch.tensor([x+[v]*(n-len(x)) for x in X])
@torch.inference_mode()
def gen(T,s,d):
    m.eval(); out=[None]*len(T); o=sorted(range(len(T)),key=lambda i:len(T[i]))
    for a in range(0,len(o),64):
        b=o[a:a+64]; x=padd([ids(T[i],s) for i in b],pad).cuda()
        with torch.autocast('cuda',dtype=torch.bfloat16): y=m.generate(input_ids=x,attention_mask=x!=pad,forced_bos_token_id=d,num_beams=1,max_new_tokens=100)
        for i,z in zip(b,tk.batch_decode(y,skip_special_tokens=True)): out[i]=z
    return out
def ev(tag):
    res={}
    for k,t in TE.items():
        h=gen([heard(r[3]) for r in t],KM,EN); g=gen([r[2] for r in t],EN,KM)
        res[k]=(round(sum(chrf(a,r[2]) for a,r in zip(h,t))/len(t),1),round(sum(chrf(nk(a),nk(r[3])) for a,r in zip(g,t))/len(t),1))
        json.dump([(r[3],r[2],a,b) for r,a,b in zip(t,h,g)],open(f'ev_{tag}_{k}.json','w',encoding='utf-8'),ensure_ascii=False)
    print(tag,'khmer->english, english->khmer:',res,flush=True); return res
EV and ev('final2')
if EV: sys.exit()
for p in m.get_input_embeddings().parameters(): p.requires_grad=False
m.gradient_checkpointing_disable(); W=[p for p in m.parameters() if p.requires_grad]; ev('round1'); print('training',sum(p.numel() for p in W)//10**6,'M of',sum(p.numel() for p in m.parameters())//10**6,'M',flush=True)
LR=4e-5; opt=torch.optim.AdamW(W,lr=LR,weight_decay=.01,fused=True); sc=lambda f:LR*min(1,f/.03)*max(.05,1-f)
# Mishearings the two listeners really make (from clips not used for testing)
import difflib
cx=lambda t:re.findall(r'[\u1780-\u17b3](?:\u17d2[\u1780-\u17b3]|[\u17b4-\u17d1\u17d3])*|.',t)
CF=collections.defaultdict(list); INS=[]; tot_=0; err_=0
for f in(2,3):
    for r in json.load(open(f'../fuse/res_{f}.json',encoding='utf-8')):
        for h in r['h'].values():
            a,b=cx(r['ref']),cx(h)
            if difflib.SequenceMatcher(None,a,b,autojunk=False).ratio()<.6: continue
            for t,i,j,k,l in difflib.SequenceMatcher(None,a,b,autojunk=False).get_opcodes():
                tot_+=j-i
                if t=='equal': continue
                err_+=max(j-i,l-k)
                if t=='replace' and j-i==l-k:
                    for x,y in zip(a[i:j],b[k:l]): CF[x].append(y)
                elif t=='delete':
                    for x in a[i:j]: CF[x].append('')
                elif t=='insert': INS+=b[k:l]
print('mishearing table',len(CF),'pieces, rate',round(err_/tot_,3),flush=True)
def mis(k):
    rate=rng.choice((.03,.06,.1,.15)); o=[]
    for x in cx(k):
        if rng.random()<rate and x in CF: x=rng.choice(CF[x])
        o.append(x)
        if rng.random()<rate*.15: o.append(rng.choice(INS))
    return ''.join(o) or k
def batches():
    while True:
        pool=rng.sample(TR,min(len(TR),20000)); X=[]
        for _,_,e,k in pool:
            if rng.random()<.65: z=rng.random(); X.append((ids(mis(heard(k)) if z<.4 else heard(k) if z<.85 else k,KM),ids(e,EN)))
            else: X.append((ids(e,EN),ids(k,KM)))
        X.sort(key=lambda x:max(len(x[0]),len(x[1]))); B=[];cur=[];mx=0
        for x in X:
            l=max(len(x[0]),len(x[1]))
            if cur and max(mx,l)*(len(cur)+1)>1500: B.append(cur);cur=[];mx=0
            cur.append(x);mx=max(mx,l)
        B.append(cur); rng.shuffle(B); yield from B
AV=None;NA=0;t0=time.time();n=0;tot=0;ex=0;last=t0; m.train(); torch.cuda.empty_cache(); torch.cuda.reset_peak_memory_stats(); lf=torch.nn.CrossEntropyLoss(reduction='sum',label_smoothing=.1); from torch.utils.checkpoint import checkpoint as ckpt
def part(h,y):
    with torch.autocast('cuda',dtype=torch.bfloat16): z=m.lm_head(h)
    return lf(z.float(),y)
for b in batches():
    f=(time.time()-t0)/60/MIN
    if f>=1: break
    for g in opt.param_groups: g['lr']=sc(f)
    x=padd([a for a,_ in b],pad).cuda(); y=padd([z for _,z in b],-100); d=torch.cat([torch.full((len(b),1),eos),y[:,:-1].masked_fill(y[:,:-1]==-100,pad)],1).cuda()
    with torch.autocast('cuda',dtype=torch.bfloat16): hh=m.model(input_ids=x,attention_mask=x!=pad,decoder_input_ids=d,use_cache=False).last_hidden_state
    yy=y.cuda(); q=yy!=-100; hh=hh[q]; yy=yy[q]; l=sum(ckpt(part,hh[j:j+400],yy[j:j+400],use_reentrant=False) for j in range(0,len(yy),400))/len(yy); l.backward(); torch.nn.utils.clip_grad_norm_(W,1.0); opt.step(); opt.zero_grad(set_to_none=True); n+=1; tot+=l.item(); ex+=len(b)
    if f>.7 and n%150==0:
        with torch.no_grad(): AV=[p.float().cpu().clone() for p in W] if AV is None else [a.add_(p.float().cpu()) for a,p in zip(AV,W)]
        NA+=1
    if time.time()-last>60*(1 if ex<20000 else MIN/12): print(f'{(time.time()-t0)/60:.0f} min, step {n}, passes {ex/len(TR):.2f}, loss {tot/n:.3f}, GPU {torch.cuda.max_memory_allocated()/1e9:.1f} GB',flush=True); last=time.time(); tot=0; n0=n; n=0
del opt; torch.cuda.empty_cache()
with torch.no_grad():
    for p,a in zip(W,AV or []): p.copy_(a/NA)
print('averaged',NA); ev('after2'); m.save_pretrained('out2'); tk.save_pretrained('out2'); print('saved')
