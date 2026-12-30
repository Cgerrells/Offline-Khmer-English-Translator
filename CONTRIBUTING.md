# How to help

**English** · [ខ្មែរ](CONTRIBUTING.km.md)

Thank you for wanting to help. You don't need to be a programmer: **people who speak Khmer can help the most.**

## Without programming

- **Try it and tell me what went wrong.** Use the [report form](https://github.com/Gercoa-Labs/Offline-Khmer-English-Translator/issues/new/choose). There is one for wrong translations and one for other problems.
- **Check the Khmer.** Is the wording natural? Is the voice clear? Which everyday words does it miss?
- **Try another device.** Only a Fire Max 11 with LineageOS and a Galaxy S26 Ultra have been tested. "It works on my…" is useful too.
- **Share ideas or experience** in [Discussions](https://github.com/Gercoa-Labs/Offline-Khmer-English-Translator/discussions), especially about open Khmer data, small models, and several people talking at once.

**Please keep private things private.** Everything here is public. Don't post recordings, names or conversations of people who haven't agreed to it. A made-up sentence that shows the same mistake works just as well.

## With code

1. For anything bigger than a small fix, open an issue or a discussion first, so we don't both do the same work.
2. Fork this repository and make your change in [`source/`](source). [Its README](source/README.md) explains how to build the app.
3. In `source/flutter_app`, run `flutter analyze` and `flutter test`. Add a test if you change how something behaves.
4. Open a pull request. Say what changed, why, and which device you tried it on.

`source/` is a copy of the code behind the latest release. An accepted change is also carried over to the working copy, and appears in the app with the next release.

### What the app must keep doing

- **Work fully offline.** No internet permission, no cloud service, no account.
- **Accuracy first, speed second.**
- **Never invent.** If a sentence wasn't clear, show **(Unclear)** instead of a guess.
- **Translate what was said.** Swearing is part of normal speech and isn't filtered or softened.
- **Fit the device.** The tablet version has to run with about 4 GB of memory.

### Models and data

Suggestions are welcome. Please include a link, the licence, the size, and any test results. A model or data set can only be used if its licence allows it to be shared with the app.

## Licence

By contributing, you agree that your work is shared under the [GNU GPL v3](LICENSE), like the rest of the source code. Only send work you have the right to share. New models, tools and data are credited in [CREDITS.md](CREDITS.md).

## Be kind

Be patient and respectful. People here have different languages and different experience.
