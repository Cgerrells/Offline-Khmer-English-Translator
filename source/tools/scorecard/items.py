# Fixed test list: spoken sentences that are not close copies of any training line.
import json,random,re,pyarrow.parquet as pq,collections
nk=lambda t:re.sub(r'[\s\u200b\u17d4\u17d5?!.,"\'()\-…«»“”]','',t); g=lambda t:{t[i:i+5] for i in range(len(t)-4)}
ix=collections.defaultdict(set)
for i,d in enumerate({nk(r['transcript']) for r in json.load(open('../mt/ddd.json',encoding='utf-8')) if r['transcript']}):
    for x in g(d): ix[x].add(i)
random.seed(11); P=collections.defaultdict(list); seen=set(); drop=0
for s in('00009','00026'):
    for i,r in enumerate(pq.read_table(f'../ddd/{s}.parquet',columns=['transcript','speaker_id','duration','en_translate','topic']).to_pylist()):
        k=nk(r['transcript'] or '')
        if not(1.5<r['duration']<9) or len(k)<8 or k in seen or not r['en_translate']: continue
        q=g(k); c=collections.Counter(a for x in q for a in ix.get(x,()))
        if c and c.most_common(1)[0][1]/len(q)>.6: drop+=1; continue
        seen.add(k); P[r['speaker_id']].append(dict(s=s,i=i,km=r['transcript'],en=r['en_translate'],who=r['speaker_id'],dur=r['duration'],topic=r['topic']))
print({k:len(v) for k,v in P.items()},'dropped as too close to training',drop)
for v in P.values(): random.shuffle(v)
one=[dict(v[j],d=('close','room','far room')[j%3]) for v in P.values() for j in range(min(len(v),105 if len(v)>400 else 25))]; W=list(P); two=[]
for j in range(60):
    a,b=random.sample(W,2) if len(W)>1 else (W[0],W[0]); two.append(dict(a=random.choice(P[a]),b=random.choice(P[b]),ov=(.25,.6)[j%2]))
json.dump(dict(one=one,two=two),open('items.json','w',encoding='utf-8'),ensure_ascii=False); print(len(one),len(two),collections.Counter(q['topic'] for q in one).most_common(6))
