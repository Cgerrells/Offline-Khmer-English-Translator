# Clean the pairs, score how well each Khmer and English line match (LaBSE), hold out tests.
import zipfile,re,random,json,sys,time,torch,unicodedata; from transformers import AutoTokenizer,AutoModel
def rd(c):
    z=zipfile.ZipFile(f'opus/{c}.zip'); r=lambda e:z.read(f'{c}.en-km.{e}').decode('utf-8').split('\n'); return [(c,e,k) for e,k in zip(r('en'),r('km'))]
tag=re.compile(r'<[^>]*>|\{[^}]*\}|♪|#'); snd=re.compile(r'\([^)]*\)|\[[^\]]*\]')
def cl(t): t=unicodedata.normalize('NFC',t).replace('\u200b','').replace('\ufeff',''); t=snd.sub(' ',tag.sub(' ',t)); return re.sub(r'\s+',' ',t).strip(' -–—"“”')
kh=lambda t:len(re.findall(r'[\u1780-\u17ff]',t)); la=lambda t:len(re.findall(r'[A-Za-z]',t)); P={}
for c in('Tatoeba','OpenSubtitles','TED2020','tico-19','GlobalVoices','QED'):
    for s,e,k in rd(c):
        e,k=cl(e),cl(k)
        if not(2<=len(e)<=220 and 2<=len(k)<=330) or kh(k)<2 or kh(k)<.6*sum(ch.isalpha() or '\u1780'<=ch<='\u17ff' for ch in k) or la(e)<2 or kh(e): continue
        if len(k)>5*len(e)+12 or len(e)>3*len(k)+12: continue
        P.setdefault((e,k),s)
X=[(s,e,k) for (e,k),s in P.items()]; print('after cleaning',len(X),flush=True)
t=AutoTokenizer.from_pretrained('labse'); m=AutoModel.from_pretrained('labse',torch_dtype=torch.float16).cuda().eval()
def emb(T):
    o=sorted(range(len(T)),key=lambda i:len(T[i])); out=torch.zeros(len(T),768,dtype=torch.float16)
    with torch.inference_mode():
        for a in range(0,len(o),384):
            b=o[a:a+384]; q=t([T[i] for i in b],padding=True,truncation=True,max_length=96,return_tensors='pt').to('cuda'); out[b]=torch.nn.functional.normalize(m(**q).pooler_output.float(),dim=-1).half().cpu()
    return out
t0=time.time(); A=emb([x[1] for x in X]); B=emb([x[2] for x in X]); S=(A.float()*B.float()).sum(1).tolist(); print('scored in',round(time.time()-t0),flush=True)
with open('scored.jsonl','w',encoding='utf-8') as f:
    for (s,e,k),v in zip(X,S): f.write(json.dumps([s,round(v,3),e,k],ensure_ascii=False)+'\n')
import collections; H=collections.Counter(int(v*10) for (s,_,_),v in zip(X,S) if s=='OpenSubtitles'); print(sorted(H.items()))
sys.stdout.reconfigure(encoding='utf-8'); random.seed(2)
for lo in(.3,.5,.6,.7,.8):
    q=[(e,k) for (s,e,k),v in zip(X,S) if lo<=v<lo+.1 and s=='OpenSubtitles']; print('==',lo,len(q)); [print('  ',e,'|',k) for e,k in random.sample(q,min(6,len(q)))]
