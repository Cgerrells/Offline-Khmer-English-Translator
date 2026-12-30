/// Turns text into sound without the system's text-to-speech service, which some
/// tablets don't have.
abstract class SpeechEngine {
  /// Whether this engine has a voice for the language. False until [load] is done.
  bool canSpeak({required bool khmer});

  /// Finds the voices. Never throws; without voice files [canSpeak] stays false.
  Future<void> load();

  /// Speaks [text] and completes when it has been heard, or was stopped.
  /// [speed] is a multiplier: 1 is normal, 2 twice as fast.
  /// [onTabletSpeaker] forces the built-in speaker; otherwise the sound goes to
  /// earbuds when they are connected.
  Future<void> speak(
    String text, {
    required bool khmer,
    required double speed,
    required bool onTabletSpeaker,
  });

  /// Stops the sound at once and drops the rest of the current text.
  Future<void> stop();
}
