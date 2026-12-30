# Offline Khmer ↔ English Voice Translator

> ## 📴 Works completely offline
> **No Wi-Fi. No mobile data. No SIM card. No account.** Everything runs on the device, even in flight mode or far from any signal. You only need the internet once, to download the app.

I'm developing a completely offline Khmer-English voice translation application for Android. I test it on an Amazon Fire Max 11 tablet and a Samsung Galaxy S26 Ultra phone.

This project started as a way to help my family communicate more easily across a language barrier.

It uses locally running AI models for speech recognition, translation, and speech output. No internet connection, cloud service, or external device is required during use.

The application is still under development, and I'm looking to connect with others working on Khmer language processing, offline translation, and Android AI applications.

My goal is to create something useful for my family and, eventually, share it with anyone else who might benefit.

Feedback, suggestions, and collaboration are welcome: see **[how to help](CONTRIBUTING.md)** or **[report a problem](https://github.com/Cgerrells/Offline-Khmer-English-Translator/issues/new/choose)**.

## Download

One file. Download it, tap **Install**, open it. The language files are built in, and the app sets itself up.

| | | |
|---|---|---|
| **[⬇ Tablet version](https://github.com/Cgerrells/Offline-Khmer-English-Translator/releases/latest/download/KhmerTranslator-tablet.apk)** | 1.1 GB | For tablets and most phones |
| **[⬇ Phone version](https://github.com/Cgerrells/Offline-Khmer-English-Translator/releases/latest/download/KhmerTranslator-phone.apk)** | 2.1 GB | For recent top-end phones with 12 GB of memory or more. Better Khmer to English. |

- **[How to install](INSTALL.md)**, step by step
- **[How to use it](GUIDE.md)**: conversations, headphones, face-to-face view, names, fixing a line
- **[How it works](HOW-IT-WORKS.md)**: technical layout of both versions
- **[Privacy](PRIVACY.md)**: what the app keeps on the device

It's an early test version for Android, free for **non-commercial use**. Tested on two devices only: a Fire Max 11 with LineageOS and a Galaxy S26 Ultra. Translations can be wrong, so don't rely on it for anything important (medical, legal, money or safety).

## Video

https://github.com/user-attachments/assets/57e09cce-fb06-40ae-ad5a-1ba2b05f883e

Just under three minutes, with sound ([download](https://github.com/Cgerrells/Offline-Khmer-English-Translator/raw/main/video/khmer-translator-promo.mp4)). It opens with a drawn example of a conversation using headphones, then shows the app on a phone: the face-to-face view, and fixing a line. The drawn scenes use the app's real voices, with the waits shortened. The phone pictures are the app's own screens with example sentences, not a live recording. After that, the screens are real recordings from the Fire Max 11, and the translation scenes marked "Real time" are not sped up. The sentences were picked because the app translated them correctly, except the one that shows how to fix a line. It still makes mistakes.

Khmer speech: [DDD-Cambodia corpus](https://huggingface.co/datasets/KrorngAI/DDD-Cambodia-khmer-speech-dataset-parquet-000-159-en-translate) by Digital Divide Data (CC BY-SA 4.0). The app's Khmer voice is khmer-tts-female-v2 by sengtha (CC BY-SA 4.0), and its English voice is Piper. The English speaker and the narrator are computer voices (Kokoro).

## New in the latest test version

- **Face-to-face view:** lay the phone between two people. Each side of the screen faces its own reader and has its own talk button. You can turn it on and off.
- **Fix a line:** when a translation is wrong, type or say what it really means. The app remembers that sentence and uses your words the next time it hears it.
- **What I've learned:** a list of every fix. It stays on the device, and you can remove any of it.

## Screenshots

### On a phone

Example sentences, drawn by the app at the size of a Galaxy S26 Ultra screen.

<img src="screenshots/phone-conversation.png" alt="A conversation on the phone" width="250"> <img src="screenshots/phone-face-to-face.png" alt="The face-to-face view: the top half is turned round for the person across the table" width="250"> <img src="screenshots/phone-fix.png" alt="Fixing the meaning of a line" width="250">

### On the tablet

Screens from the Fire Max 11, showing test sentences.

![Start screen](screenshots/start.png)

![A conversation translated from Khmer to English](screenshots/conversation.png)

<img src="screenshots/upright.png" alt="The same conversation with the tablet held upright" width="400">

## Technical layout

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

The full layout of each version, with every model and the test results, is in [HOW-IT-WORKS.md](HOW-IT-WORKS.md).

## Made with

- **Built with:** [Flutter](https://flutter.dev), [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx), [ONNX Runtime](https://github.com/microsoft/onnxruntime) and [llama.cpp](https://github.com/ggml-org/llama.cpp)
- **Listening:** [Sota ASR Khmer](https://huggingface.co/muyleanging/Sota-ASR-Khmer-26M-ONNX) by Ing Muyleang, [Krama ASR v3](https://huggingface.co/Nukthean/krama-asr-khmer) by Nukthean, [Parakeet](https://huggingface.co/nvidia/parakeet-tdt_ctc-110m) by NVIDIA and [Whisper](https://github.com/openai/whisper) by OpenAI
- **Translating:** [NLLB-200](https://huggingface.co/facebook/nllb-200-distilled-600M) by Meta AI and [Hy-MT3](https://huggingface.co/tencent/Hy-MT3-1.8B) by Tencent
- **Speaking:** [khmer-tts-female-v2](https://huggingface.co/sengtha/khmer-tts-female-v2) by sengtha and [Piper](https://github.com/rhasspy/piper) by the Rhasspy project
- **Coding partners:** [Qwen](https://huggingface.co/Qwen/Qwen4-35B-A3B) by Alibaba's Qwen team, running on our own computers, wrote much of the code and tests. [Claude](https://claude.com/claude-code) by Anthropic planned, reviewed and wrote the rest with it.

Every model, tool, voice and data set is listed with its author, link and licence in **[CREDITS.md](CREDITS.md)**.

## Source code, licences and credits

The app's source code is in [`source/`](source) under the [GNU GPL v3](LICENSE). One of the translators (NLLB) may only be used non-commercially, so the download may too.
