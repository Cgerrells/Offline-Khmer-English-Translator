import json,concurrent.futures as cf,subprocess,zipfile,os,random,sys; sys.stdout.reconfigure(encoding='utf-8')
W={'OpenSubtitles','Tatoeba','TED2020','QED','tico-19','GlobalVoices'}
c=[x for x in json.load(open('api.json'))['corpora'] if x['corpus'] in W]
def g(x):
    f=x['corpus']+'.zip'; subprocess.run(['curl','-sL','--max-time','90','-o',f,x['url']])
    try: return x['corpus'],x['alignment_pairs'],[(i.filename,i.file_size) for i in zipfile.ZipFile(f).infolist()]
    except Exception as e: return x['corpus'],repr(e),x['url']
with cf.ThreadPoolExecutor(3) as ex:
    for r in ex.map(g,c): print(*r)
random.seed(1); z=zipfile.ZipFile('OpenSubtitles.zip'); n=z.namelist(); r=lambda e:z.read([x for x in n if x.endswith(e)][0]).decode('utf-8').split('\n')
en,km=r('.en'),r('.km'); print(len(en),len(km),'distinct',len(set(zip(en,km))))
for i in random.sample(range(len(en)-1),25): print(en[i],'|',km[i])
