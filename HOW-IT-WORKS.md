# How it works

**English** · [ខ្មែរ](HOW-IT-WORKS.km.md)

Technical layout of the two versions.

> **📴 Everything below runs on the device, with no Wi-Fi and no mobile data.** The app doesn't even have Android's internet permission, so it can't go online.

Both versions are the same app. The only difference is which translator does **Khmer to English**:

| | Tablet version | Phone version |
|---|---|---|
| Khmer to English | NLLB-200 600M, further trained for this app | Hy-MT3-1.8B, cut down and further trained for this app |
| English to Khmer | NLLB-200 600M, further trained for this app | the same NLLB |
| Everything else | the same | the same |
| Download | 1.1 GB | 2.1 GB |
| Language files on the device | 1.3 GB | 2.3 GB |
| Measured on | Fire Max 11, 4 GB of memory | Galaxy S26 Ultra, 16 GB of memory |
| Typical wait after the app has the sentence | about 2 to 3 s | about 1 to 1.5 s |

The app also waits for about 0.7 s of silence to know that a sentence has ended. See [Test times](#test-times).

## Tablet version

```mermaid
flowchart TD
    MIC["Microphone<br/>16 kHz"] --> CUT["Find the sentence<br/>ends at 0.7 s of silence, 20 s at most"]
    CUT --> VAD{"Is it a voice?<br/>Silero VAD"}
    VAD -- no --> DROP["Ignored"]
    VAD -- yes --> WHO["Who talks when?<br/>pyannote segmentation 3.0"]
    WHO -- "one at a time" --> LANG
    WHO -- "two at once" --> SEP["Separate the voices<br/>our own model"] --> LANG
    LANG{"Khmer or English?<br/>Whisper tiny"}

    LANG -- Khmer --> SOTA["First listener<br/>Sota ASR Khmer"]
    LANG -- Khmer --> KRAMA["Second listener<br/>Krama ASR v3"]
    SOTA --> MIX["Combine both"]
    KRAMA --> MIX
    LANG -- English --> PARA["Parakeet 110M"]

    MIX --> OK{"Clear enough?"}
    PARA --> OK
    OK -- no --> UNCLEAR["(Unclear)"]
    OK -- yes --> FIX{"Fixed by you before?"}
    FIX -- yes --> CARD
    FIX -- no --> NLLB["<b>NLLB-200 600M</b><br/>both directions"]
    NLLB --> CARD["Line on the screen"]

    WHO --> VOICE["Whose voice?<br/>3D-Speaker CAM++"] --> CARD
    CARD --> TTS["Read aloud<br/>Khmer: VITS · English: Piper"]

    style NLLB fill:#f2b84b,color:#07262c,stroke:#f2b84b
```

## Phone version

```mermaid
flowchart TD
    MIC["Microphone<br/>16 kHz"] --> CUT["Find the sentence<br/>ends at 0.7 s of silence, 20 s at most"]
    CUT --> VAD{"Is it a voice?<br/>Silero VAD"}
    VAD -- no --> DROP["Ignored"]
    VAD -- yes --> WHO["Who talks when?<br/>pyannote segmentation 3.0"]
    WHO -- "one at a time" --> LANG
    WHO -- "two at once" --> SEP["Separate the voices<br/>our own model"] --> LANG
    LANG{"Khmer or English?<br/>Whisper tiny"}

    LANG -- Khmer --> SOTA["First listener<br/>Sota ASR Khmer"]
    LANG -- Khmer --> KRAMA["Second listener<br/>Krama ASR v3"]
    SOTA --> MIX["Combine both"]
    KRAMA --> MIX
    LANG -- English --> PARA["Parakeet 110M"]

    MIX --> OK{"Clear enough?"}
    PARA --> OK
    OK -- no --> UNCLEAR["(Unclear)"]
    OK -- yes --> FIX{"Fixed by you before?"}
    FIX -- yes --> CARD
    FIX -- "no, Khmer" --> HOT{"Phone too hot?"}
    HOT -- no --> HYMT["<b>Hy-MT3, our cut-down version</b><br/>Khmer to English, llama.cpp"]
    HOT -- yes --> NLLB["<b>NLLB-200 600M</b>"]
    FIX -- "no, English" --> NLLB
    HYMT --> CARD["Line on the screen"]
    NLLB --> CARD

    WHO --> VOICE["Whose voice?<br/>3D-Speaker CAM++"] --> CARD
    CARD --> TTS["Read aloud<br/>Khmer: VITS · English: Piper"]

    style HYMT fill:#f2b84b,color:#07262c,stroke:#f2b84b
    style NLLB fill:#f2b84b,color:#07262c,stroke:#f2b84b
```

The diagrams show what depends on what. To save time, the app starts some steps early or side by side, for example listening while it works out whose voice it is.

## The steps

| Step | What it does | Model | Runs with |
|---|---|---|---|
| Find the sentence | Follows the background noise level and cuts at a pause. Long talk is cut at its quietest point. | none, plain code | Dart |
| Is it a voice? | Drops taps, traffic and other noise. | Silero VAD | sherpa-onnx |
| Who talks when? | Finds the parts where two people talk at once. | pyannote segmentation 3.0 | ONNX Runtime |
| Separate the voices | Splits overlapping talk into two sounds. | our own | ONNX Runtime |
| Khmer or English? | Picks the listener for the sentence. | Whisper tiny | sherpa-onnx |
| First Khmer listener | Turns sound into Khmer text. | Sota ASR Khmer (26M) | ONNX Runtime |
| Second Khmer listener | Listens again, using both the sound and its own knowledge of Khmer. | Krama ASR v3 | ONNX Runtime |
| Combine | Scores mixed versions of both texts with both models and keeps the best. | none | Dart |
| English listener | Turns sound into English text. | Parakeet TDT-CTC 110M | sherpa-onnx |
| Clear enough? | Shows **(Unclear)** when the two Khmer listeners disagree too much, or when too many English words aren't real words. | none | Dart |
| Translate | See the table at the top. | NLLB-200 600M, Hy-MT3-1.8B | ONNX Runtime, llama.cpp |
| Whose voice? | Compares the voice with the people it knows. | 3D-Speaker CAM++ | sherpa-onnx |
| Read aloud | Speaks the translation. | khmer-tts-female-v2, Piper "kristin" | ONNX Runtime, sherpa-onnx |

The app itself is written in Flutter (Dart), with small Kotlin and C++ parts for sound, setup and llama.cpp.

## Why two versions?

The larger translator got more Khmer to English sentences fully right in our tests (54% against 51% of 492 written sentences) and fewer wrong (1.2% against 2.2%). On the phone it takes about half a second a sentence. On the tablet it took over five seconds and ran out of memory, so the tablet uses NLLB, at about one second.

NLLB does English to Khmer on both. The larger translator had more sentences fully right (70% against 68% of 392), but also more that said something wrong (2.3% against 0.5%), and a wrong sentence is worse than a clumsy one.

## Test times

From the moment the app has the whole sentence to the finished translation. Khmer sentences by one person, played through a TV. Add about 0.7 s for the pause the app waits for.

**Phone** (Galaxy S26 Ultra, build 74, 29 December 2026):

| Sentence | Sort out the voices | Finish listening | Translate | **Total** |
|---|---|---|---|---|
| 7 s of speech | 0.15 s | 0.23 s | 0.41 s | **0.8 s** |
| 10 s | 0.47 s | 0.18 s | 0.44 s | **1.1 s** |
| 16 s, first | 0.66 s | 0.22 s | 0.57 s | **1.4 s** |
| 16 s, second | 0.68 s | 0.20 s | 0.73 s | **1.6 s** |

Listening starts while the voices are still being sorted out, so its column shows only what is left to do. Android's Power saving mode made almost no difference.

**Tablet** (Fire Max 11, build 59, 26 December 2026), two runs of each clip:

| Clip | Total |
|---|---|
| 1 | 2.7 s, 2.4 s |
| 2 | 2.3 s, 2.0 s |
| 3 | 2.9 s, 3.0 s |
| 4 | 3.0 s, 3.0 s |
| **Average** | **2.7 s** |

Translating alone takes about 1.1 s on the tablet. The tablet has had newer builds since, which have not been timed again.

Other things that take time:

- The first sentence after opening the app is slower, because the language files are still loading: up to about 6 s on the tablet.
- Two people talking at once takes much longer, and the times vary a lot.
- A hot device gets slower.

## How good is it?

Khmer to English, 157 spoken test sentences, with the tablet's translator at an earlier stage:

| Where the speaker is | Fully right | Partly right | Wrong | Shown as unclear, or nothing |
|---|---|---|---|---|
| Close | 27% | 65% | 7% | 0% |
| Across a room | 20% | 65% | 8% | 8% |
| Far away in a noisy room | 6% | 25% | 2% | 67% |

"Partly right" includes any missing detail or small mistake. Please read these numbers with care:

- A local AI model graded the meaning, not a Khmer speaker. The same goes for the translator comparison above.
- The sentences were read out by a few people, not everyday family talk.
- Distance and noise were simulated on a computer.

## Setup and storage

```mermaid
flowchart LR
    APK["One download<br/>app + language files"] -- "first start:<br/>unpack and check" --> DISK["Language files<br/>in the app's own folder"]
    DISK --> APP["Translator"]
    APP <--> DATA["Names, voices, fixes,<br/>conversation: only here"]
```

Every language file has a SHA-256 code, and the app checks it while unpacking. On an empty virtual phone in flight mode, both versions set themselves up in under a minute. Real devices may take longer.

To keep the downloads small, NLLB's word list was cut from 256,206 word pieces for 200 languages to the 113,481 that Khmer and English use. We translated over 1,300 test sentences, in both directions, with the full list and with the short one. All but one came out exactly the same. In that one, two words had exactly the same score, so either could have been picked.

## Source code and credits

The app's source code is in [`source/`](source), under the GNU GPL v3. The language files have their own licences; see [CREDITS.md](CREDITS.md). NLLB is for **non-commercial use only**, so this download is too.
