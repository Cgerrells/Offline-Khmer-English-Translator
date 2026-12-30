import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../ai/speaker_registry.dart';
import '../app/translator_controller.dart';
import 'theme.dart';

/// Font size of the newest transcript line's main text.
///
/// Base size by text length; narrower screens get smaller text; never under 24.
/// Khmer lines pass [khmer] and get 0.72 of the size.
double newestTextSize(int length, double width, {bool khmer = false}) {
  final base = switch (length) {
    <= 40 => 60.0,
    <= 80 => 48.0,
    <= 140 => 38.0,
    _ => 30.0,
  };
  var size = base;
  if (width < 900) size *= 0.85;
  if (width < 600) size *= 0.6;
  if (khmer) size *= 0.72;
  return size < 24 ? 24 : size;
}

/// Big round start/stop button with a ring and glow that follow the input level.
class ListenButton extends StatelessWidget {
  const ListenButton({
    super.key,
    required this.isListening,
    required this.level,
    required this.isHearingSpeech,
    required this.onPressed,
    this.isBusy = false,
  });

  final bool isListening;
  final ValueListenable<double> level;
  final bool isHearingSpeech;
  final bool isBusy;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: isListening ? 'Stop listening' : 'Start listening',
      child: SizedBox(
        width: 136,
        height: 136,
        child: Material(
          type: MaterialType.transparency,
          child: InkResponse(
            onTap: onPressed,
            radius: 52,
            containedInkWell: false,
            customBorder: const CircleBorder(),
            child: ValueListenableBuilder<double>(
              valueListenable: level,
              builder: (context, rawLevel, _) {
                final l = isListening ? rawLevel.clamp(0.0, 1.0) : 0.0;
                return Stack(
                  alignment: Alignment.center,
                  children: [
                    // Soft glow that breathes with the input level.
                    AnimatedScale(
                      scale: isListening ? 0.82 + l * 0.30 : 0.82,
                      duration: const Duration(milliseconds: 120),
                      curve: Curves.easeOut,
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 250),
                        width: 132,
                        height: 132,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: AppColors.accent.withValues(alpha: isListening ? 0.18 : 0),
                        ),
                      ),
                    ),
                    // Level ring in gold, just outside the background ring.
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 120),
                      curve: Curves.easeOut,
                      width: 132,
                      height: 132,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: AppColors.accent.withValues(alpha: isListening ? 0.35 + l * 0.65 : 0.18),
                          width: isListening ? 3 + l * 3 : 3,
                          strokeAlign: BorderSide.strokeAlignCenter,
                        ),
                      ),
                    ),
                    // The ivory disc (104 px visible) with a 10 px ring of the
                    // background around it: 124 px in total.
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 250),
                      curve: Curves.easeInOut,
                      width: 124,
                      height: 124,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: AppColors.text,
                        border: Border.all(color: AppColors.background, width: 10),
                        boxShadow: const [
                          BoxShadow(color: Color(0x73000000), blurRadius: 16, offset: Offset(0, 4)),
                        ],
                      ),
                      child: isBusy
                          ? const Padding(
                              padding: EdgeInsets.all(28),
                              child: CircularProgressIndicator(strokeWidth: 3, color: AppColors.background),
                            )
                          : Icon(
                              isListening ? Icons.stop_rounded : Icons.mic_rounded,
                              size: 48,
                              color: AppColors.background,
                            ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// A dot in the speaker's colour and their name in gold.
class SpeakerChip extends StatelessWidget {
  const SpeakerChip({super.key, required this.name, required this.colorIndex, this.unconfirmed = false, this.fontSize = 17});

  final String name;
  final int colorIndex;

  /// Text size of the name.
  final double fontSize;

  /// Shows a small `?` badge: we are still asking who this is.
  final bool unconfirmed;

  @override
  Widget build(BuildContext context) {
    final color = SpeakerPalette.color(colorIndex);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 9, height: 9, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: AppColors.accent, fontWeight: FontWeight.w500, fontSize: fontSize),
          ),
        ),
        if (unconfirmed) ...[
          const SizedBox(width: 6),
          Container(
            key: const ValueKey('unconfirmed-badge'),
            width: 16,
            height: 16,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: color.withValues(alpha: 0.35), shape: BoxShape.circle),
            child: Text('?', style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w800, height: 1)),
          ),
        ],
      ],
    );
  }
}

/// One transcript line: speaker chip, time, English (large) and Khmer (smaller).
///
/// The newest line is set very large; older lines are small.
class UtteranceCard extends StatelessWidget {
  const UtteranceCard({
    super.key,
    required this.utterance,
    required this.speaker,
    required this.showKhmer,
    required this.onTapSpeaker,
    this.prompt,
    this.unconfirmed = false,
    this.onPlay,
    this.playing = false,
    this.newest = false,
    this.onMore,
    this.onFix,
  });

  /// Shown under the text after a divider (the "Is this …?" question).
  final Widget? prompt;
  final bool unconfirmed;
  final Utterance utterance;
  final Speaker? speaker;
  final bool showKhmer;
  final ValueChanged<Speaker> onTapSpeaker;

  /// When set, a play button appears at the end of the header row.
  final VoidCallback? onPlay;

  /// True while this card's translation is being read aloud.
  final bool playing;

  /// Opens the line's actions (delete, change speaker).
  final VoidCallback? onMore;

  /// True for the newest line: shown very large.
  final bool newest;

  /// When set on the newest line, a "Fix" button opens the fix screen.
  final VoidCallback? onFix;

  @override
  Widget build(BuildContext context) {
    final localizations = MaterialLocalizations.of(context);
    final time = localizations.formatTimeOfDay(
      TimeOfDay.fromDateTime(utterance.time),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    final width = MediaQuery.sizeOf(context).width;
    final isKhmerMain = utterance.fromEnglish && utterance.khmer.isNotEmpty;
    final mainText = isKhmerMain ? utterance.khmer : utterance.english;
    final mainSize = newest ? newestTextSize(mainText.length, width, khmer: isKhmerMain) : 24.0;
    final mainStyle = newest
        ? (isKhmerMain
            ? TextStyle(
                fontFamily: AppFonts.khmer,
                color: AppColors.text,
                fontSize: mainSize,
                fontWeight: FontWeight.w600,
                height: 1.5,
              )
            : TextStyle(
                fontFamily: AppFonts.display,
                color: AppColors.text,
                fontSize: mainSize,
                height: 1.12,
                letterSpacing: -0.6,
              ))
        : TextStyle(
            color: AppColors.text.withValues(alpha: 0.82),
            fontSize: 24,
            height: 1.4,
          );
    final secondSize = newest ? (width < 600 ? 20.0 : 25.0) : 16.0;
    final secondStyle = TextStyle(color: AppColors.secondaryText, fontSize: secondSize, height: 1.6);

    final fixButton = onFix == null || !newest
        ? null
        : TextButton.icon(
            key: const ValueKey('fix-line-button'),
            onPressed: onFix,
            style: TextButton.styleFrom(
              foregroundColor: AppColors.accent,
              minimumSize: const Size(48, 48),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              visualDensity: VisualDensity.compact,
            ),
            icon: const Icon(Icons.edit_rounded, size: 18),
            label: const Text('Fix'),
          );

    return Padding(
      padding: EdgeInsets.only(top: newest ? 16 : 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Tooltip(
                  message: 'Name this speaker, pick who it is, or merge with another',
                  waitDuration: const Duration(milliseconds: 600),
                  child: Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(100),
                      onTap: speaker == null ? null : () => onTapSpeaker(speaker!),
                      child: SpeakerChip(
                        name: speaker?.name ?? 'Speaker',
                        colorIndex: speaker?.colorIndex ?? 0,
                        unconfirmed: unconfirmed,
                        fontSize: newest ? 20 : 17,
                      ),
                    ),
                    ),
                  ),
                ),
              ),
              // A phone held upright has no room for both; the newest line was said just now.
              if (fixButton == null || width >= 480)
                Text(
                  time,
                  style: const TextStyle(
                    color: AppColors.secondaryText,
                    fontSize: 12,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ?fixButton,
              if (onPlay != null)
                IconButton(
                  tooltip: playing ? 'Stop' : 'Play translation',
                  constraints: const BoxConstraints.tightFor(width: 48, height: 48),
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                  iconSize: 26,
                  color: (newest || playing) ? AppColors.accent : AppColors.secondaryText,
                  icon: Icon(playing ? Icons.stop_rounded : Icons.volume_up_rounded),
                  onPressed: onPlay,
                ),
              if (onMore != null)
                IconButton(
                  tooltip: 'Delete or change speaker',
                  constraints: const BoxConstraints.tightFor(width: 48, height: 48),
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                  iconSize: 24,
                  color: AppColors.secondaryText,
                  icon: const Icon(Icons.more_vert_rounded),
                  onPressed: onMore,
                ),
            ],
          ),
          SizedBox(height: newest ? 12 : 6),
          // English speech: the Khmer translation is the big text and
          // the English transcription the small one, both always shown.
          if (isKhmerMain) ...[
            SelectableText(mainText, style: mainStyle),
            const SizedBox(height: 10),
            SelectableText(utterance.english, style: secondStyle),
          ] else ...[
            SelectableText(mainText, style: mainStyle),
            if (utterance.fromEnglish) ...[
              const SizedBox(height: 10),
              // No Khmer translation: say so instead of leaving a gap.
              SelectableText(
                TranslatorController.untranslatedCardText,
                style: secondStyle,
              ),
            ] else if (showKhmer && utterance.khmer.isNotEmpty) ...[
              const SizedBox(height: 10),
              SelectableText(utterance.khmer, style: secondStyle),
            ],
          ],
          // Show on every line that was corrected, newest or not.
          if (utterance.fixed) ...[
            const SizedBox(height: 6),
            Row(
              children: const [
                Icon(Icons.check_circle_rounded, size: 16, color: AppColors.accent),
                SizedBox(width: 6),
                Text(
                  'Fixed by you',
                  style: TextStyle(color: AppColors.secondaryText, fontSize: 14),
                ),
              ],
            ),
          ],
          if (prompt != null) ...[
            const SizedBox(height: 10),
            const Divider(height: 1, color: AppColors.tertiaryText),
            const SizedBox(height: 4),
            prompt!,
          ],
        ],
      ),
    );
  }
}

/// The question under a transcript line: "Is this Mom?" ✓ ✗, or "Who is this? ›" ×.
class RecognitionPrompt extends StatelessWidget {
  const RecognitionPrompt.guess({
    super.key,
    required String this.name,
    required this.colorIndex,
    required VoidCallback this.onYes,
    required VoidCallback this.onNo,
    this.onMic,
    this.listening = false,
  })  : onOpen = null,
        onDismiss = null;

  const RecognitionPrompt.whoIsThis({
    super.key,
    required VoidCallback this.onOpen,
    required VoidCallback this.onDismiss,
    this.onMic,
    this.listening = false,
  })  : name = null,
        colorIndex = 0,
        onYes = null,
        onNo = null;

  final String? name;
  final int colorIndex;
  final VoidCallback? onYes;
  final VoidCallback? onNo;
  final VoidCallback? onOpen;
  final VoidCallback? onDismiss;

  /// 🎤: answer by voice (the next thing anyone says).
  final VoidCallback? onMic;

  /// An answer is being listened for: the 🎤 pulses.
  final bool listening;

  static const _minTap = Size(48, 48);

  Widget _mic() => AnswerMicButton(tooltip: 'Answer by voice', listening: listening, onPressed: onMic);

  @override
  Widget build(BuildContext context) {
    final color = SpeakerPalette.color(colorIndex);
    if (name != null) {
      return Row(
        children: [
          Expanded(
            child: Text(
              'Is this $name?',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: AppColors.text, fontSize: 17, fontWeight: FontWeight.w600),
            ),
          ),
          if (onMic != null) _mic(),
          IconButton(
            tooltip: 'Yes, this is $name',
            constraints: BoxConstraints.tight(_minTap),
            onPressed: onYes,
            icon: Icon(Icons.check_rounded, color: color),
          ),
          IconButton(
            tooltip: 'No, not $name',
            constraints: BoxConstraints.tight(_minTap),
            onPressed: onNo,
            icon: const Icon(Icons.close_rounded, color: AppColors.secondaryText),
          ),
        ],
      );
    }
    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: onOpen,
              style: TextButton.styleFrom(
                foregroundColor: AppColors.accent,
                minimumSize: const Size(48, 48),
                textStyle: const TextStyle(fontFamily: AppFonts.body, fontFamilyFallback: [AppFonts.khmer], fontSize: 17, fontWeight: FontWeight.w600),
              ),
              child: const Text('Who is this? ›'),
            ),
          ),
        ),
        if (onMic != null) _mic(),
        IconButton(
          tooltip: 'Not now',
          constraints: BoxConstraints.tight(_minTap),
          onPressed: onDismiss,
          icon: const Icon(Icons.close_rounded, color: AppColors.secondaryText),
        ),
      ],
    );
  }
}

/// 🎤 button for answering by voice; pulses while an answer is being listened for.
class AnswerMicButton extends StatelessWidget {
  const AnswerMicButton({super.key, required this.tooltip, required this.listening, required this.onPressed});

  final String tooltip;
  final bool listening;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      constraints: BoxConstraints.tight(const Size(48, 48)),
      onPressed: onPressed,
      icon: listening
          ? const _Pulse(key: ValueKey('answer-mic-pulse'), child: Icon(Icons.mic_rounded, color: AppColors.listening))
          : const Icon(Icons.mic_none_rounded, color: AppColors.secondaryText),
    );
  }
}

class _Pulse extends StatefulWidget {
  const _Pulse({super.key, required this.child});
  final Widget child;

  @override
  State<_Pulse> createState() => _PulseState();
}

class _PulseState extends State<_Pulse> with SingleTickerProviderStateMixin {
  late final AnimationController _anim =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 700))..repeat(reverse: true);

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
        opacity: Tween<double>(begin: 0.35, end: 1).animate(_anim),
        child: ScaleTransition(scale: Tween<double>(begin: 0.9, end: 1.15).animate(_anim), child: widget.child),
      );
}

/// "Translating…" row with a spinner shown below the transcript. As soon as
/// there are [words] of the sentence being translated, it shows those.
class TranslatingRow extends StatelessWidget {
  const TranslatingRow({super.key, required this.count, this.words});

  final int count;
  final ValueListenable<String>? words;

  @override
  Widget build(BuildContext context) {
    final words = this.words;
    if (words == null) return _row('');
    return ValueListenableBuilder<String>(
      valueListenable: words,
      builder: (context, soFar, _) => _row(soFar.trim()),
    );
  }

  Widget _row(String soFar) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: Row(
        children: [
          const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2.2, color: AppColors.accent),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              soFar.isNotEmpty
                  ? '$soFar…'
                  : count > 1
                      ? 'Translating $count clips…'
                      : 'Translating…',
              style: soFar.isNotEmpty
                  ? const TextStyle(color: AppColors.text, fontSize: 26, height: 1.3)
                  : const TextStyle(color: AppColors.secondaryText, fontSize: 16),
            ),
          ),
        ],
      ),
    );
  }
}

/// Amber banner with a message, an optional action and a close button.
class ErrorBanner extends StatelessWidget {
  const ErrorBanner({
    super.key,
    required this.message,
    required this.onDismiss,
    this.actionLabel,
    this.onAction,
    this.secondaryLabel,
    this.onSecondary,
  });

  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final String? secondaryLabel;
  final VoidCallback? onSecondary;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 14, 6, 14),
        decoration: BoxDecoration(
          color: AppColors.warningBackground,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.warning.withValues(alpha: 0.35)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.only(top: 1),
              child: Icon(Icons.warning_rounded, color: AppColors.warning, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(message, style: const TextStyle(color: AppColors.text, fontSize: 15, height: 1.35)),
                  if (actionLabel != null && onAction != null) ...[
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 20,
                      children: [
                        _bannerButton(actionLabel!, onAction!),
                        if (secondaryLabel != null && onSecondary != null)
                          _bannerButton(secondaryLabel!, onSecondary!),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            IconButton(
              onPressed: onDismiss,
              tooltip: 'Dismiss',
              icon: const Icon(Icons.close_rounded, size: 18, color: AppColors.secondaryText),
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
      ),
    );
  }
}

Widget _bannerButton(String label, VoidCallback onPressed) => TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        foregroundColor: AppColors.accent,
        padding: EdgeInsets.zero,
        minimumSize: const Size(0, 36),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: const TextStyle(fontFamily: AppFonts.body, fontFamilyFallback: [AppFonts.khmer], fontSize: 15, fontWeight: FontWeight.w600),
      ),
      child: Text(label),
    );

/// Centers [child] and limits it to [kMaxContentWidth] on wide windows.
class ContentWidth extends StatelessWidget {
  const ContentWidth({super.key, required this.child, this.maxWidth = kMaxContentWidth});

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(constraints: BoxConstraints(maxWidth: maxWidth), child: child),
    );
  }
}