# Scorecard part 2: English from the exact tablet translator files. usage: trans.py <nllb dir> <tag>
import sys,json,glob,re,os,time; d,tag=sys.argv[1:3]; os.chdir('../mt'); src=open('tabtest.py',encoding='utf-8').read(); exec(src.split('t0=time.time(); res={}')[0].replace('intra_op_num_threads=6','intra_op_num_threads=8')); os.chdir('../score')
R=[r for f in sorted(glob.glob('heard_?.json')) for r in json.load(open(f,encoding='utf-8'))]; t0=time.time()
for r in R:
    r.pop('e',None)
    if r['kind']=='one': r['out']=tr(r['heard'],'km','en') if r['heard'] else r['heard']; r['perfect']=tr(heard(r['km']),'km','en')
    else: r['out']=[tr(h,'km','en') if h else h for h in r['heard']]
json.dump(R,open(f'out_{tag}.json','w',encoding='utf-8'),ensure_ascii=False); print(tag,len(R),round(time.time()-t0))
