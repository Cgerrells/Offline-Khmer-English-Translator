# Credits

Khmer Translator is built on other people's work. The app shows this list in Settings › About.

The app's own source code is under the GNU GPL v3 (see [LICENSE](LICENSE)). The language files built into the download
keep their own licences, listed here. **NLLB is for non-commercial use only**, so the download as a whole is too.

## Speech recognition
- **Sota ASR Khmer** by Ing Muyleang (muyleanging), Indriya Khmer models.
  https://huggingface.co/muyleanging/Sota-ASR-Khmer-26M-ONNX
  Shipped with this app with the author's permission. The model's own licence is a preview licence: personal use,
  evaluation and research. To use it elsewhere, please ask the author.
- **Krama ASR v3** by Nukthean (Apache-2.0): second Khmer listener, converted for this app.
- **Parakeet TDT-CTC 110M** by NVIDIA (CC-BY 4.0), converted by k2-fsa.
- **Whisper tiny** by OpenAI (MIT): tells English from other languages.
- **Silero VAD** by the Silero Team (MIT): tells voices from noise.
- **pyannote segmentation 3.0** by pyannote (MIT): works out who talks when.
- **Our own voice separation**, trained for this app on Khmer and English speech from DDD-Cambodia (Digital Divide
  Data / KrorngAI, CC BY-SA 4.0), OpenSLR 42 (Google, CC BY-SA 4.0), FLEURS (Google, CC BY 4.0) and LibriSpeech
  (CC BY 4.0). The model is licensed CC BY-SA 4.0. Builds 50 to 52 used Conv-TasNet from the Asteroid project.
- **English word list**: FrequencyWords by Hermit Dave (CC BY-SA 4.0), from OpenSubtitles, kept to the words that are also in
  dwyl/english-words (Unlicense). The shortened list is licensed CC BY-SA 4.0.

## Translation
- **Hy-MT3-1.8B** by Tencent. Apache-2.0. Its translations taught the NLLB translator below. The phone version holds a
  changed version: cut down to the Khmer and English word pieces, further trained for this app, and shrunk to 4 bits. Run with **llama.cpp** by ggml.org (MIT).
- **NLLB-200 distilled 600M** by Meta AI (No Language Left Behind). CC-BY-NC 4.0: non-commercial use only.
  ONNX conversion by Xenova.
- Further trained for this app on Khmer and English text from OpenSubtitles (opensubtitles.org), TED2020, TICO-19,
  GlobalVoices, QED, CCAligned, NLLB and Wikimedia, collected by OPUS, and on transcripts from the **DDD-Cambodia**
  speech corpus by Digital Divide Data (CC BY-SA 4.0), with English by TranslateKH, shared by KrorngAI.
- The Hy-MT3 version also learned from Khmer web text in **FineWeb2** by Hugging Face (ODC-By 1.0), Khmer and English
  **Wikipedia** (CC BY-SA 4.0) and sentences from **Tatoeba** (CC BY 2.0). The original Hy-MT3 translated them.

## Voices
- **khmer-tts-female-v2** by sengtha (CC BY-SA 4.0), trained on the DDD-Cambodia corpus, converted for this app.
- **Piper "kristin"** (public domain LibriVox recordings), with **eSpeak NG** (GPL v3).
- **3D-Speaker CAM++** by Alibaba (Apache-2.0): voice matching.

## Changes to the models
Many of these models were converted, shrunk or further trained for this app, so mistakes may be ours and not their authors'.

## Runtime
- **sherpa-onnx** by the k2-fsa / Next-gen Kaldi team (Apache-2.0). https://github.com/k2-fsa/sherpa-onnx
- **ONNX Runtime** by Microsoft (MIT), **flutter_onnxruntime** by masic.ai.

## Fonts
- **Outfit**, **Kantumruy Pro**, **Bodoni Moda** and **Moul** (SIL Open Font License).
