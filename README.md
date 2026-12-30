<p align="center"><img src="images/banner.png" alt="Khmer Translator: an offline Khmer to English and English to Khmer voice translator for Android" width="100%"></p>

<h1 align="center">Offline Khmer ↔ English Voice Translator</h1>

<p align="center">A free Android app that listens, translates and speaks, <b>with no internet connection</b>.</p>

<p align="center">
<a href="https://github.com/Gercoa-Labs/Offline-Khmer-English-Translator/releases/latest"><img src="https://img.shields.io/github/v/release/Gercoa-Labs/Offline-Khmer-English-Translator?label=release&color=f2b84b" alt="Latest release"></a>
<img src="https://img.shields.io/badge/platform-Android-0b5f6b" alt="Platform: Android">
<img src="https://img.shields.io/badge/internet-not_needed-2e7d32" alt="Internet: not needed">
<a href="LICENSE"><img src="https://img.shields.io/badge/source-GPL--3.0-0b5f6b" alt="Source code: GPL-3.0"></a>
</p>

<p align="center"><b>English</b> · <a href="README.km.md">ខ្មែរ</a></p>

<p align="center"><a href="#download">Download</a> · <a href="INSTALL.md">Install</a> · <a href="GUIDE.md">User guide</a> · <a href="HOW-IT-WORKS.md">How it works</a> · <a href="PRIVACY.md">Privacy</a> · <a href="CONTRIBUTING.md">Contribute</a></p>

---

Khmer Translator turns spoken **Khmer (Cambodian) into English** and spoken **English into Khmer**, on an Android phone or tablet. Speech recognition, translation and text-to-speech all run on the device.

> **📴 Works completely offline.** No Wi-Fi, no mobile data, no SIM card and no account. It works in flight mode and far from any signal. You only need the internet once, to download the app.

I started this project to help my family talk more easily across a language barrier, and I'm sharing it with anyone else who might benefit.

## Features

- **Two-way voice translation.** It works out whether each sentence is Khmer or English by itself.
- **Reads translations aloud** in a Khmer or an English voice.
- **Works with headphones.** You hear English in your ears, and the other person hears Khmer from the device.
- **Face-to-face view.** Lay the device on the table, and each half of the screen faces its own reader.
- **Remembers voices.** Give people names, and the app shows who said what.
- **Learns your corrections.** Fix a line once, and it uses your words the next time it hears that sentence.
- **Tells you when it's unsure.** If it couldn't hear a sentence well enough, it says **(Unclear)**.
- **Private.** The app has no internet permission. [What it keeps on the device](PRIVACY.md)

## Download

One file, with the language models built in. Download it, tap **Install** and open it.

| Version | Size | Best for |
|---|---|---|
| **[⬇ Tablet version](https://github.com/Gercoa-Labs/Offline-Khmer-English-Translator/releases/latest/download/KhmerTranslator-tablet.apk)** | 1.1 GB | Tablets and most phones |
| **[⬇ Phone version](https://github.com/Gercoa-Labs/Offline-Khmer-English-Translator/releases/latest/download/KhmerTranslator-phone.apk)** | 2.1 GB | Recent top-end phones with 12 GB of memory or more. Better Khmer to English. |

Not sure? Take the tablet version. The [step-by-step install guide](INSTALL.md) covers Samsung phones, updates and common problems.

> [!IMPORTANT]
> This is an early version, and translations can be wrong. Don't rely on it for anything important (medical, legal, money or safety). It has been tested on two devices: a Fire Max 11 running LineageOS and a Galaxy S26 Ultra.

## See it in action

https://github.com/user-attachments/assets/57e09cce-fb06-40ae-ad5a-1ba2b05f883e

Just under three minutes, with sound ([download](https://github.com/Gercoa-Labs/Offline-Khmer-English-Translator/raw/main/video/khmer-translator-promo.mp4)).

<details>
<summary>What is real in this video, and whose voices you hear</summary>

<br>

It opens with a drawn example of a conversation using headphones, then shows the app on a phone: the face-to-face view, and fixing a line. The drawn scenes use the app's real voices, with the waits shortened. The phone pictures are the app's own screens with example sentences, not a live recording. After that, the screens are real recordings from the Fire Max 11, and the translation scenes marked "Real time" are not sped up. The sentences were picked because the app translated them correctly, except the one that shows how to fix a line. It still makes mistakes.

Khmer speech: [DDD-Cambodia corpus](https://huggingface.co/datasets/KrorngAI/DDD-Cambodia-khmer-speech-dataset-parquet-000-159-en-translate) by Digital Divide Data (CC BY-SA 4.0). The app's Khmer voice is khmer-tts-female-v2 by sengtha (CC BY-SA 4.0), and its English voice is Piper. The English speaker and the narrator are computer voices (Kokoro).

</details>

### Screenshots

<p align="center">
<img src="screenshots/phone-conversation.png" alt="A Khmer and English conversation translated on a phone" width="30%">
<img src="screenshots/phone-face-to-face.png" alt="Face-to-face view: the top half is turned round for the person across the table" width="30%">
<img src="screenshots/phone-fix.png" alt="Correcting the meaning of a translated line" width="30%">
</p>
<p align="center"><sub>Phone: example sentences, drawn by the app at the size of a Galaxy S26 Ultra screen.</sub></p>

<p align="center"><img src="screenshots/conversation.png" alt="A conversation translated from Khmer to English on a Fire Max 11 tablet" width="92%"></p>
<p align="center"><sub>Tablet: test sentences on a Fire Max 11.</sub></p>

## How it works

```mermaid
flowchart LR
    MIC["Microphone"] --> CLEAN["Find the sentence,<br/>drop noise,<br/>separate voices"]
    CLEAN --> LANG{"Language?"}
    LANG -- Khmer --> KM["Two Khmer listeners,<br/>combined"]
    LANG -- English --> EN["English listener"]
    KM --> T1["<b>Khmer to English</b><br/>Tablet: NLLB<br/>Phone: Hy-MT3, cut down"]
    EN --> T2["<b>English to Khmer</b><br/>NLLB on both"]
    T1 --> OUT["Screen, speaker<br/>or headphones"]
    T2 --> OUT
    CLEAN --> WHO["Whose voice?"] --> OUT
```

| Measured | Tablet (Fire Max 11) | Phone (Galaxy S26 Ultra) |
|---|---|---|
| Khmer to English | NLLB-200 600M | Hy-MT3-1.8B, cut down |
| English to Khmer | NLLB-200 600M | NLLB-200 600M |
| Typical wait after a sentence ends | about 3 to 4 s | about 2 s |

In an earlier test with the tablet's translator, close to the microphone, 27% of Khmer sentences came out fully right, 65% partly right and 7% wrong. An AI model did the grading. [How it works](HOW-IT-WORKS.md) has the full layout of both versions, every model, the test times and the limits of these tests.

## Questions

**Does it really work without internet?** Yes. The app doesn't have Android's internet permission, so it can't go online.

**Is there an iPhone version?** No, only Android.

**Is it free?** Yes, for **non-commercial use**. One of the translation models (NLLB) allows only that.

**Is it as good as an interpreter?** No. It helps in everyday conversations, but it makes mistakes, above all with noise or several people talking at once.

## Contributing and support

People who speak Khmer can help the most. Feedback, ideas and code are welcome.

- [Report a wrong translation or a problem](https://github.com/Gercoa-Labs/Offline-Khmer-English-Translator/issues/new/choose)
- [Ask a question or share an idea](https://github.com/Gercoa-Labs/Offline-Khmer-English-Translator/discussions)
- [How to help](CONTRIBUTING.md)

## Built with

- **Built with:** [Flutter](https://flutter.dev), [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx), [ONNX Runtime](https://github.com/microsoft/onnxruntime) and [llama.cpp](https://github.com/ggml-org/llama.cpp)
- **Listening:** [Sota ASR Khmer](https://huggingface.co/muyleanging/Sota-ASR-Khmer-26M-ONNX) by Ing Muyleang, [Krama ASR v3](https://huggingface.co/Nukthean/krama-asr-khmer) by Nukthean, [Parakeet](https://huggingface.co/nvidia/parakeet-tdt_ctc-110m) by NVIDIA and [Whisper](https://github.com/openai/whisper) by OpenAI
- **Translating:** [NLLB-200](https://huggingface.co/facebook/nllb-200-distilled-600M) by Meta AI and [Hy-MT3](https://huggingface.co/tencent/Hy-MT3-1.8B) by Tencent
- **Speaking:** [khmer-tts-female-v2](https://huggingface.co/sengtha/khmer-tts-female-v2) by sengtha and [Piper](https://github.com/rhasspy/piper) by the Rhasspy project
- **Coding partners:** [Qwen](https://huggingface.co/Qwen/Qwen4-35B-A3B) by Alibaba's Qwen team, running on our own computers, wrote much of the code and tests. [Claude](https://claude.com/claude-code) by Anthropic planned, reviewed and wrote the rest with it.

Every model, tool, voice and data set is listed with its author, link and licence in **[CREDITS.md](CREDITS.md)**.

## Licence

The [source code](source) is under the [GNU GPL v3](LICENSE). The language models keep their own licences, listed in [CREDITS.md](CREDITS.md). Because NLLB is for non-commercial use only, the download as a whole is too.
