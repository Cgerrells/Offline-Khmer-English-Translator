# Credits

Khmer Translator is built on other people's work. The app shows this list in Settings › About.

The app's own source code is under the GNU GPL v3 (see [LICENSE](LICENSE)). The language files built into the download
keep their own licences, listed here. **NLLB is for non-commercial use only**, so the download as a whole is too.

## Speech recognition
- **[Sota ASR Khmer](https://huggingface.co/muyleanging/Sota-ASR-Khmer-26M-ONNX)** by Ing Muyleang (muyleanging), Indriya Khmer models.
  Shipped with this app with the author's permission. The model's own licence is a preview licence: personal use,
  evaluation and research. To use it elsewhere, please ask the author.
- **[Krama ASR v3](https://huggingface.co/Nukthean/krama-asr-khmer)** by Nukthean (Apache-2.0), built on [EmbeddingGemma 2](https://huggingface.co/google/embeddinggemma-2) by Google
  (Apache-2.0): second Khmer listener, converted for this app.
- **[Parakeet TDT-CTC 110M](https://huggingface.co/nvidia/parakeet-tdt_ctc-110m)** by NVIDIA (CC-BY 4.0), converted by [k2-fsa](https://github.com/k2-fsa).
- **[Whisper tiny](https://github.com/openai/whisper)** by OpenAI (MIT): tells English from other languages.
- **[Silero VAD](https://github.com/snakers4/silero-vad)** by the Silero Team (MIT): tells voices from noise.
- **[pyannote segmentation 3.0](https://huggingface.co/pyannote/segmentation-3.0)** by pyannote (MIT): works out who talks when.
- **Our own voice separation**, trained for this app on Khmer and English speech from [DDD-Cambodia](https://huggingface.co/datasets/KrorngAI/DDD-Cambodia-khmer-speech-dataset-parquet-000-159-en-translate) (Digital Divide
  Data / KrorngAI, CC BY-SA 4.0), [OpenSLR 42](https://openslr.org/42/) (Google, CC BY-SA 4.0), [FLEURS](https://huggingface.co/datasets/google/fleurs) (Google, CC BY 4.0) and [LibriSpeech](https://www.openslr.org/12/)
  (CC BY 4.0). The model is licensed CC BY-SA 4.0. Builds 50 to 52 used Conv-TasNet from the [Asteroid](https://github.com/asteroid-team/asteroid) project.
- **English word list**: [FrequencyWords](https://github.com/hermitdave/FrequencyWords) by Hermit Dave (CC BY-SA 4.0), from OpenSubtitles, kept to the words that are also in
  [dwyl/english-words](https://github.com/dwyl/english-words) (Unlicense). The shortened list is licensed CC BY-SA 4.0.

## Translation
- **[Hy-MT3-1.8B](https://huggingface.co/tencent/Hy-MT3-1.8B)** by Tencent. Apache-2.0. Its translations taught the NLLB translator below. The phone version holds a
  changed version: cut down to the Khmer and English word pieces, further trained for this app, and shrunk to 4 bits. Run with **[llama.cpp](https://github.com/ggml-org/llama.cpp)** by ggml.org (MIT).
- **[NLLB-200 distilled 600M](https://huggingface.co/facebook/nllb-200-distilled-600M)** by Meta AI (No Language Left Behind). CC-BY-NC 4.0: non-commercial use only.
  [ONNX conversion](https://huggingface.co/Xenova/nllb-200-distilled-600M) by Xenova.
- Further trained for this app on Khmer and English text from [OpenSubtitles](https://www.opensubtitles.org), TED2020, TICO-19,
  GlobalVoices, QED, CCAligned, NLLB and Wikimedia, collected by [OPUS](https://opus.nlpl.eu), and on transcripts from the **[DDD-Cambodia](https://huggingface.co/datasets/KrorngAI/DDD-Cambodia-khmer-speech-dataset-parquet-000-159-en-translate)**
  speech corpus by Digital Divide Data (CC BY-SA 4.0), with English by [TranslateKH](https://translatekh.mptc.gov.kh/), shared by KrorngAI.
- The Hy-MT3 version also learned from Khmer web text in **[FineWeb2](https://huggingface.co/datasets/HuggingFaceFW/fineweb-2)** by Hugging Face (ODC-By 1.0), Khmer and English
  **[Wikipedia](https://www.wikipedia.org)** (CC BY-SA 4.0) and sentences from **[Tatoeba](https://tatoeba.org)** (CC BY 2.0). The original Hy-MT3 translated them.

## Voices
- **[khmer-tts-female-v2](https://huggingface.co/sengtha/khmer-tts-female-v2)** by sengtha (CC BY-SA 4.0), trained on the DDD-Cambodia corpus, converted for this app.
- **[Piper](https://github.com/rhasspy/piper) "kristin"**, by the Rhasspy project (public domain [LibriVox](https://librivox.org) recordings), with
  **[eSpeak NG](https://github.com/espeak-ng/espeak-ng)** by its contributors (GPL v3).
- **[3D-Speaker CAM++](https://github.com/modelscope/3D-Speaker)** by Alibaba (Apache-2.0): voice matching.

## Changes to the models
Many of these models were converted, shrunk or further trained for this app, so mistakes may be ours and not their authors'.

## What the app is built with
- **[Flutter](https://flutter.dev)** and **[Dart](https://dart.dev)** by Google (BSD-3-Clause), and **[Kotlin](https://kotlinlang.org)** by JetBrains (Apache-2.0).
- **[sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx)** by the k2-fsa / Next-gen Kaldi team (Apache-2.0).
- **[ONNX Runtime](https://github.com/microsoft/onnxruntime)** by Microsoft (MIT), through **[flutter_onnxruntime](https://github.com/masicai/flutter_onnxruntime)** by masic.ai.
- **[llama.cpp](https://github.com/ggml-org/llama.cpp)** by ggml.org (MIT).
- Flutter packages: [record](https://pub.dev/packages/record) by cow-level.ovh; [flutter_tts](https://pub.dev/packages/flutter_tts) by
  eyedeadevelopment.com; [wakelock_plus](https://pub.dev/packages/wakelock_plus) and [share_plus](https://pub.dev/packages/share_plus) by the
  Flutter Community; [shared_preferences](https://pub.dev/packages/shared_preferences), [path_provider](https://pub.dev/packages/path_provider),
  [url_launcher](https://pub.dev/packages/url_launcher) and [material_ui](https://pub.dev/packages/material_ui) by the Flutter team.

## Who and what helped make it
- **Qwen**, collaborator and coder. Several copies of [Qwen4-35B-A3B](https://huggingface.co/Qwen/Qwen4-35B-A3B) by the
  [Qwen team](https://huggingface.co/Qwen) at Alibaba, customised and running on the project's own computers, wrote much of the app's code and
  tests. They also graded the translations in the test results.
- **[Claude](https://claude.com/claude-code)** by Anthropic planned the work, reviewed Qwen's code, wrote other parts, and trained and tested the models.
- **[PyTorch](https://pytorch.org)** by the PyTorch Foundation, **[Transformers](https://github.com/huggingface/transformers)** by Hugging Face and
  **[ONNX](https://github.com/onnx/onnx)** by its community, for training and converting the models.
- **[LaBSE](https://huggingface.co/sentence-transformers/LaBSE)** by Google, to pick good sentence pairs for training.
- **[Android Studio](https://developer.android.com/studio)** and the Android SDK by Google, and **[scrcpy](https://github.com/Genymobile/scrcpy)** by Genymobile, for
  building the app and recording its screen.
- **[HyperFrames](https://github.com/heygen-com/hyperframes)** by HeyGen and the **[Kokoro](https://huggingface.co/hexgrad/Kokoro-82M)** voice by hexgrad, for the video.

## Fonts
- **[Outfit](https://fonts.google.com/specimen/Outfit)**, **[Kantumruy Pro](https://fonts.google.com/specimen/Kantumruy+Pro)**, **[Bodoni Moda](https://fonts.google.com/specimen/Bodoni+Moda)** and **[Moul](https://fonts.google.com/specimen/Moul)** (SIL Open Font License).
