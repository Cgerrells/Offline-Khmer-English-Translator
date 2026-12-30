import 'package:flutter/foundation.dart';

/// Does the listening and translating of a clip ahead of time, so a later
/// [translate] of the same clip reuses the finished steps instead of running
/// the models again.
///
/// [prepare] joins the same queue as `translate`, so the models never run at
/// the same time. It never throws and changes no speaker state; when it is
/// cancelled with [cancelPrepared] the steps are simply not remembered, and
/// `translate` runs them again.
abstract class EarlyTranslator {
  /// Listens to and translates [chunkWav] ahead of time. Never throws.
  void prepare(Uint8List chunkWav);

  /// Stops a running or queued [prepare] at its next step boundary, and stops
  /// the decoder between two words. Cancelling an old clip never stops a
  /// newer one, and never cancels a `translate` call.
  void cancelPrepared();

  /// The translation so far of the clip being worked on, in English or Khmer:
  /// '' at the start of each clip and after each translate or cancel. For
  /// clips with several pieces it shows the piece in progress.
  ValueListenable<String> get partialEnglish;
}
