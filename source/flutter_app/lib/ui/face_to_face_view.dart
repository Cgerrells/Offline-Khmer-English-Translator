import 'package:material_ui/material_ui.dart';

import '../ai/ondevice/language_lock.dart';
import '../app/translator_controller.dart';
import 'theme.dart';
import 'widgets.dart';

/// Two people sit across a table: the bottom half is English, the top half is
/// the same line in Khmer turned 180 degrees, each with its own talk button.
class FaceToFaceView extends StatelessWidget {
  const FaceToFaceView({super.key, required this.controller, required this.onFix, this.errorBanner});

  final TranslatorController controller;

  /// Opens the fix screen for a line.
  final void Function(Utterance) onFix;

  /// What went wrong, with the main screen's buttons to solve it.
  final Widget? errorBanner;

  /// What one side shows of a line: its own words, or why there are none.
  static String _words(Utterance u, {required bool khmer}) {
    final own = khmer ? u.khmer : u.english;
    if (own.isNotEmpty) return own;
    return u.english == TranslatorController.notUnderstoodCardText
        ? TranslatorController.notUnderstoodCardText
        : TranslatorController.untranslatedCardText;
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: ListenableBuilder(
          listenable: Listenable.merge([
            c,
            c.settings,
            if (c.heat != null) c.heat!.isHot,
          ]),
          builder: (context, _) {
            final width = MediaQuery.sizeOf(context).width;
            return Column(
              children: [
                Expanded(child: _half(context, c, width, khmer: true)),
                Container(height: 1, color: AppColors.accent.withValues(alpha: 0.5)),
                Expanded(child: _half(context, c, width, khmer: false)),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _half(BuildContext context, TranslatorController c, double width, {required bool khmer}) {
    final utterances = c.utterances;
    final newest = utterances.isEmpty ? null : utterances.last;
    final previous = utterances.length > 1 ? utterances[utterances.length - 2] : null;
    final side = khmer ? SpokenLanguage.khmer : SpokenLanguage.english;
    final talking = c.talking == side;

    final mainText = newest == null ? '' : _words(newest, khmer: khmer);
    final mainSize = newestTextSize(mainText.length, width, khmer: khmer);
    final mainStyle = TextStyle(
      fontFamily: khmer ? AppFonts.khmer : AppFonts.display,
      color: AppColors.text,
      fontSize: mainSize,
      height: khmer ? 1.5 : 1.12,
      fontWeight: khmer ? FontWeight.w600 : null,
      letterSpacing: khmer ? null : -0.6,
    );
    final smallStyle = TextStyle(
      color: AppColors.secondaryText,
      fontSize: 19,
      height: 1.4,
      fontFamily: khmer ? AppFonts.khmer : null,
    );

    final name = newest == null ? null : c.speaker(newest.speakerId)?.name ?? 'Speaker';
    final time = newest == null
        ? null
        : MaterialLocalizations.of(context).formatTimeOfDay(
            TimeOfDay.fromDateTime(newest.time),
            alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
          );

    Widget content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The line before the newest: small and dimmed, its name above it.
        if (previous != null) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(
              c.speaker(previous.speakerId)?.name ?? 'Speaker',
              style: const TextStyle(color: AppColors.tertiaryText, fontSize: 13),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
            child: Text(
              _words(previous, khmer: khmer),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: smallStyle.copyWith(color: AppColors.secondaryText.withValues(alpha: 0.7)),
            ),
          ),
        ],
        // The newest line: its name (and, on the English side, Fix and Close) above it.
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  name ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: AppColors.accent, fontSize: 17),
                ),
              ),
              if (time != null)
                Text(
                  time,
                  style: const TextStyle(
                    color: AppColors.secondaryText,
                    fontSize: 12,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              if (!khmer) ...[
                TextButton.icon(
                  key: const ValueKey('face-fix'),
                  onPressed: newest == null ? null : () => onFix(newest),
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.accent,
                    minimumSize: const Size(48, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: const Icon(Icons.edit_rounded, size: 18),
                  label: const Text('Fix'),
                ),
                IconButton(
                  tooltip: 'Close face-to-face view',
                  constraints: const BoxConstraints.tightFor(width: 48, height: 48),
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                  iconSize: 22,
                  color: AppColors.secondaryText,
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => c.settings.faceToFace = false,
                ),
              ],
            ],
          ),
        ),
        // The error banner sits at the top of the English half.
        if (!khmer && errorBanner != null)
          Flexible(
            flex: 3,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: errorBanner,
            ),
          ),
        if (!khmer && c.heat?.isHot.value == true)
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(
              'Phone is hot: using the faster translator',
              style: TextStyle(color: AppColors.secondaryText, fontSize: 13),
            ),
          ),
        // The words: a long line scrolls; every new one starts at its first words.
        Expanded(
          child: SingleChildScrollView(
            key: ObjectKey(newest),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text(mainText, style: mainStyle),
          ),
        ),
        if (!khmer && c.pendingCount > 0)
          const Padding(
            padding: EdgeInsets.only(bottom: 6),
            child: Text(
              'Translating…',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.secondaryText, fontSize: 13),
            ),
          ),
        // The talk button: always visible, at least 60 high, full width.
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: SizedBox(
            height: 60,
            width: double.infinity,
            child: FilledButton.icon(
              key: ValueKey(khmer ? 'talk-khmer' : 'talk-english'),
              onPressed: () => c.talk(side),
              style: FilledButton.styleFrom(
                backgroundColor: talking ? AppColors.accent : AppColors.cardRaised,
                foregroundColor: talking ? AppColors.background : AppColors.text,
                minimumSize: const Size.fromHeight(60),
              ),
              icon: Icon(talking ? Icons.mic_rounded : Icons.mic_none_rounded),
              label: Text(
                khmer
                    ? (talking
                        ? '\u1780\u17c6\u1796\u17bb\u1784\u179f\u17d2\u178a\u17b6\u1794\u17cb'
                        : '\u1785\u17bb\u1785\u178a\u17be\u1798\u17d2\u1794\u17b8\u1793\u17b7\u1799\u17b6\u1799')
                    : (talking ? 'Listening' : 'Tap to talk'),
                style: const TextStyle(fontSize: 18),
              ),
            ),
          ),
        ),
      ],
    );
    if (khmer) content = RotatedBox(quarterTurns: 2, child: content);
    return content;
  }
}
