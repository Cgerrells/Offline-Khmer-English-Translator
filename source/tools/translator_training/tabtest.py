import sys,json,re,os,time,numpy as np,onnxruntime as ort; from transformers import AutoTokenizer; sys.stdout.reconfigure(encoding='utf-8')
src=open('train.py',encoding='utf-8').read(); exec('def chrf('+src.split('def chrf(')[1].split('def padd')[0]); exec(re.search(r'^nk=.*$',src,re.M)[0]); exec(re.search(r'^def heard.*$',src,re.M)[0])
d,tag=sys.argv[1],sys.argv[2]; o=ort.SessionOptions(); o.intra_op_num_threads=6; E,D=(ort.InferenceSession(f'{d}/{f}',o,providers=['CPUExecutionProvider']) for f in('encoder_model_quantized.onnx','decoder_kv.onnx'))
tk=AutoTokenizer.from_pretrained('nllb'); L={k:tk.convert_tokens_to_ids(v) for k,v in(('en','eng_Latn'),('km','khm_Khmr'))}
def tr(t,s,g):
    i=np.array([[L[s]]+tk(t,add_special_tokens=False)['input_ids']+[2]]); a=np.ones_like(i); h=E.run(['last_hidden_state'],{'input_ids':i,'attention_mask':a})[0]
    ps=pc=np.zeros((24,16,1,64),'f4'); x=[2,L[g]]; out=[]
    for n in range(100):
        r=dict(zip([q.name for q in D.get_outputs()],D.run(None,{'input_ids':np.array([x]),'encoder_hidden_states':h,'encoder_attention_mask':a,'use_cache_branch':np.array([n>0]),'to_khmer':np.array([g=='km']),'past_self':ps,'past_cross':pc})))
        ps=r['present_self']; pc=r['present_cross'] if n==0 else pc; y=int(r['next_ids'].ravel()[0])
        if y==2: break
        out.append(y); x=[y]
    return tk.decode(out,skip_special_tokens=True)
t0=time.time(); res={}; log=[]
for k,n in(('subtitles',70),('tatoeba',70),('fleurs',20)):
    T=json.load(open(f'ev_after_{k}.json',encoding='utf-8'))[:n]; a=[];b=[]
    for km,en,_,_ in T: h=tr(heard(km),'km','en'); g=tr(en,'en','km'); a.append(chrf(h,en)); b.append(chrf(nk(g),nk(km))); log.append((k,km,en,h,g))
    res[k]=(round(np.mean(a),1),round(np.mean(b),1))
print(tag,'km->en, en->km',res,'seconds',round(time.time()-t0)); json.dump(log,open(f'tab_{tag}.json','w',encoding='utf-8'),ensure_ascii=False)
C=[l[1] for l in {i:(0,r) for c,i,nm,r,h in json.load(open('../pc/hyp_small.json',encoding='utf-8')) if i>=20}.values()]
print(tag,'CASUAL',[tr(heard(c.strip()),'km','en') for c in C]); print(tag,[tr(x,'en','km') for x in('Do you want some more rice?','Where did you put my keys?','Mom is not feeling well today, so she is resting.')])
