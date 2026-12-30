# Extra pairs: mined web text (CCAligned, NLLB, wikimedia), no religious lines, scored by LaBSE.
import re,itertools
src=open('prep.py',encoding='utf-8').read(); exec(src.split("for c in('Tatoeba'")[0])
rel=re.compile(r"\b(god|gods|lord|jesus|christ\w*|allah|prophet\w*|bible|gospel\w*|apostle\w*|disciple\w*|pharaoh|israel\w*|jehovah|messiah|holy|sin|sins|sinners?|righteous\w*|quran|koran|surah|scriptures?|unto|thou|thee|thy|ye|hath|moses|abraham|heavens?|believers?|disbeliev\w*|worship\w*|psalms?|church\w*|pastor|baptis\w*|resurrect\w*|angels?)\b",re.I)
web=re.compile(r"https?:|www\.|©|®|\.com|[|{}<>=_]|\d{5,}",re.I)
import io
def lines(c,ext): return io.TextIOWrapper(zipfile.ZipFile(f'opus/{c}.zip').open(f'{c}.en-km.{ext}'),encoding='utf-8',newline='\n')
random.seed(5); n0=0
for c,cap,p in(('CCAligned',400000,1),('wikimedia',15000,1),('NLLB',1100000,1)):
    k0=len(P)
    sc=lines(c,'scores') if c=='NLLB' else itertools.repeat('9')
    for e,k,v in zip(lines(c,'en'),lines(c,'km'),sc):
        if c=='NLLB' and float(v.split()[0])<1.07: continue
        e,k=cl(e),cl(k); n0+=1
        if not(6<=len(e)<=160 and 5<=len(k)<=240) or rel.search(e) or web.search(e) or web.search(k) or kh(k)<.75*sum(ch.isalpha() or '\u1780'<=ch<='\u17ff' for ch in k) or la(e)<.6*len(e) or kh(e): continue
        if len(k)>4*len(e)+12 or len(e)>2.5*len(k)+12: continue
        P.setdefault((e,k),c)
        if len(P)-k0>=cap: break
    print(c,len(P)-k0,flush=True)
X=[(s,e,k) for (e,k),s in P.items()]
exec(src.split("print('after cleaning',len(X),flush=True)\n")[1].split("with open(")[0])
with open('scored2.jsonl','w',encoding='utf-8') as f:
    for (s,e,k),v in zip(X,S):
        if v>=.75: f.write(json.dumps([s,round(v,3),e,k],ensure_ascii=False)+'\n')
import collections; print(collections.Counter((s,int(v*20)/20) for (s,_,_),v in zip(X,S) if v>=.75)); sys.stdout.reconfigure(encoding='utf-8')
for c in('CCAligned','NLLB'):
    for lo in(.75,.82,.9): q=[e for (s,e,k),v in zip(X,S) if s==c and lo<=v<lo+.07]; print('==',c,lo,len(q),random.sample(q,min(8,len(q))))
