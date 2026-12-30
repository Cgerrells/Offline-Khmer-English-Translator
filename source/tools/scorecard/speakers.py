# Scorecard: speaker labels by the app's rule (0.50, or 0.40 under 2 s), 4 people, 16 turns. Unknown people, and people saved beforehand.
import sys,numpy as np; sys.argv=['x']; sys.path.insert(0,'../cmpw'); from spk_sim import sim
z=np.load('../cmpw/emb_3dcam.npz'); E,L,D=z['E'],z['L'],z['D']
for g,nm in(('km','Khmer voices'),('en','English voices')):
    P=[p for p in sorted(set(L)) if p.startswith(g)]; r=np.random.default_rng(0); seqs=[]; ok=wrong=new=0
    for _ in range(150):
        who=r.choice(P,4,replace=False); pool={p:list(r.permutation(np.where(L==p)[0])) for p in who}; seqs.append(np.array([pool[p].pop() for p in r.choice(who,16)]))
        ref={p:[i for i in np.where((L==p)&(D>=3))[0]][:3] for p in who}
        for i in np.concatenate([[j for j in pool[p] if j not in ref[p]][:4] for p in who]).astype(int):
            s={p:max(E[i]@E[j] for j in ref[p]) for p in who}; b=max(s,key=s.get); t=.4 if D[i]<2 else .5
            if s[b]<t: new+=1
            elif b==L[i]: ok+=1
            else: wrong+=1
    n=ok+wrong+new; print(nm,len(P),'people | not saved: right %.0f%%, wrong person %.0f%%, split off %.0f%%, extra people %+.1f'%(lambda x:(x[1],x[2],x[3],x[0]))(sim(E,L,D,.5,.4,2.0,'centroid',seqs)),'| saved: right %.0f%%, wrong person %.0f%%, called new %.0f%%'%(100*ok/n,100*wrong/n,100*new/n))
