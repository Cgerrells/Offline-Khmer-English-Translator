# Text columns only of the spoken-Khmer set (transcripts by people; English by the Cambodian ministry's TranslateKH). Files 9 and 26 are kept for testing.
import pyarrow.parquet as pq,fsspec,json,concurrent.futures as cf
B='https://huggingface.co/datasets/KrorngAI/DDD-Cambodia-khmer-speech-dataset-parquet-000-159-en-translate/resolve/main/data/train-%05d-of-00034.parquet'
def one(i):
    for _ in range(3):
        try:
            with fsspec.open(B%i,block_size=2**20).open() as f: return pq.ParquetFile(f).read(columns=['transcript','en_translate','speaker_id','topic']).to_pylist()
        except Exception as e: err=e
    print(i,repr(err)[:150]); return []
R=[]
with cf.ThreadPoolExecutor(8) as ex:
    for r in ex.map(one,[i for i in range(34) if i not in(9,26)]): R+=r
json.dump(R,open('ddd.json','w',encoding='utf-8'),ensure_ascii=False); print(len(R),len({r['speaker_id'] for r in R}))
