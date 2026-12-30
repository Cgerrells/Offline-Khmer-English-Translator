# Scorecard part 3: grade the meaning of every line, blind, against each person's sentence on its own. Checks the grader first. usage: meaning.py tag [tag...] [--check]
import os,json,re,random,urllib.request,time,sys,collections,concurrent.futures as cf; sys.stdout.reconfigure(encoding='utf-8')
def chat(p):
    b=json.dumps({'model':'heretic-v3-q5','messages':[{'role':'user','content':p}],'max_tokens':12,'temperature':0,'chat_template_kwargs':{'enable_thinking':False}}).encode()
    return json.load(urllib.request.urlopen(urllib.request.Request(os.environ.get('GRADER','http://localhost:8080')+'/v1/chat/completions',b,{'Content-Type':'application/json'}),timeout=100))['choices'][0]['message'].get('content') or ''
one=lambda r,l:f'Reference: {r}\nCandidate: {l}\n\nCompare the meaning. G = the candidate says the same thing as the reference. P = the candidate says only part of it, or has a small mistake. W = the candidate is about something else or states something false. Answer with one letter: G, P or W.'
L=lambda s:(re.findall(r'\b[GPW]\b',s) or ['?'])[-1]
def selftest():  # an earlier grader called unrelated sentences "same meaning": never grade without this
    e=[r['en'] for r in json.load(open(f'out_{sys.argv[1]}.json',encoding='utf-8')) if r['kind']=='one' and len(r['en'].split())>7][:40:3]; K=[]
    for i,r in enumerate(e): w=r.split(); K+=[('G',r,r),('P',r,' '.join(w[:len(w)*3//5])),('W',r,e[(i+5)%len(e)])]
    with cf.ThreadPoolExecutor(3) as ex: ok=sum(ex.map(lambda k:L(chat(one(*k[1:])))==k[0],K))
    print('grader check:',ok,'of',len(K),'known answers right')
    if ok<.9*len(K): sys.exit('the grader is not reliable; nothing graded')
selftest()
if '--check' in sys.argv: sys.exit()
D={t:json.load(open(f'out_{t}.json',encoding='utf-8')) for t in sys.argv[1:] if t[0]!='-'}; Q=set()
for R in D.values():
    for r in R:
        if r['kind']=='one': Q|={(r['en'],r['perfect'])}|({(r['en'],r['out'])} if r['out'] else set())
        else: Q|={(r[p]['en'],o) for p in'ab' for o in r['out'] if o}
Q=sorted(Q); random.seed(1); random.shuffle(Q); t0=time.time()
def g(k):
    for _ in(0,1):
        try:
            v=L(chat(one(*k)))
            if v!='?': return k,v
        except Exception: pass
    return k,None
with cf.ThreadPoolExecutor(3) as ex: G=dict(ex.map(g,Q))
print(len(Q),'grades',round(time.time()-t0),'s, failed',sum(v is None for v in G.values())); pc=lambda a,n:f'{100*a/max(n,1):.0f}%'; row=lambda c,n:f"n={n} right {pc(c['G'],n)} partly {pc(c['P'],n)} WRONG {pc(c['W'],n)} unclear/nothing {pc(c['U'],n)}"
for t,R in D.items():
    print('==',t); O=[r for r in R if r['kind']=='one']; f=lambda r:G[r['en'],r['out']] if r['heard'] and r['out'] else 'U'
    for d in('close','room','far room'): q=[r for r in O if r['d']==d]; print(f'  {d:9}',row(collections.Counter(map(f,q)),len(q)))
    print('  perfect text',row(collections.Counter(G[r['en'],r['perfect']] for r in O),len(O))); w=[r for r in O if r['heard']]; a=[r for r in w if r['err']<=.03]; b=[r for r in w if .03<r['err']<=.15]
    print('  heard almost perfectly',row(collections.Counter(map(f,a)),len(a)),'\n  a few letters wrong',row(collections.Counter(map(f,b)),len(b)))
    for ov in(.25,.6):
        c=collections.Counter()
        for r in R:
            if r['kind']!='two' or r['ov']!=ov: continue
            for o in r['out']: a=sorted(str(G[r[p]['en'],o]) for p in'ab') if o else 0; c['unclear' if not o else 'right' if 'G' in a else 'blended' if a==['P','P'] else 'partly' if 'P' in a else 'false']+=1
        print(f'  overlap {ov}',dict(c))
json.dump([[*k,v] for k,v in G.items()],open('grades2.json','w',encoding='utf-8'),ensure_ascii=False)
