import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../ai/speaker_registry.dart';
import '../app/family_recognizer.dart';
import '../app/platform_actions.dart';
import '../app/translator_controller.dart';
import '../audio/output_route.dart';
import 'face_to_face_view.dart';
import 'fix_screen.dart';
import 'settings_screen.dart';
import 'share.dart';
import 'speaker_edit_sheet.dart';
import 'temple_stage.dart';
import 'theme.dart';
import 'widgets.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.controller, this.actions = const PlatformActions()});

  final TranslatorController controller;
  final PlatformActions actions;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _scroll = ScrollController();

  /// Sits at the top edge of the newest line.
  final _newestTop = GlobalKey();
  int _lastCount = 0;
  bool _lastPending = false;
  final _cardKeys = <String, GlobalKey>{};

  TranslatorController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    c.addListener(_onControllerChanged);
    _scrollToBottom(); // saved lines
  }

  @override
  void didUpdateWidget(HomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
    }
  }

  @override
  void dispose() {
    c.removeListener(_onControllerChanged);
    _scroll.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    final count = c.utterances.length;
    final pending = c.pendingCount > 0;
    if (count != _lastCount || pending != _lastPending) {
      // Also when the work ends: the line may have come a moment before.
      final grew = count > _lastCount || pending != _lastPending;
      _lastCount = count;
      _lastPending = pending;
      if (grew) _scrollToBottom();
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || !_scroll.hasClients) return;
      final far = _newestTop.currentContext == null; // scrolled up, not built
      await _scrollTo(far ? 0 : _newestOffset());
      if (far && mounted && _scroll.hasClients) await _scrollTo(_newestOffset());
    });
  }

  Future<void> _scrollTo(double offset) => _scroll.animateTo(
        offset,
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeOut,
      );

  /// Where the newest line reads best: offset 0, the end of the reversed list, unless the
  /// line is taller than the list. Then its top shows, with the name and the buttons.
  double _newestOffset() {
    final position = _scroll.position;
    final marker = _newestTop.currentContext?.findRenderObject();
    final list = position.context.storageContext.findRenderObject();
    if (c.pendingCount > 0 || marker is! RenderBox || list is! RenderBox) return 0;
    final hidden = -marker.localToGlobal(Offset.zero, ancestor: list).dy;
    return (position.pixels + hidden).clamp(0.0, position.maxScrollExtent);
  }

  GlobalKey _cardKey(String speakerId) => _cardKeys.putIfAbsent(speakerId, GlobalKey.new);

  void _scrollToPrompt() {
    final id = c.recognizer.activePrompt;
    if (id == null) return;
    _scrollToCard(id);
  }

  /// Scrolls to the prompt card of [id], building it on the way: when the card is
  /// not built yet, jump up by 80% of the viewport per frame until it exists.
  Future<void> _scrollToCard(String id) async {
    if (!_scroll.hasClients) return;
    var ctx = _cardKeys[id]?.currentContext;
    if (ctx == null) {
      _scroll.jumpTo(0);
      while (ctx == null) {
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || !_scroll.hasClients) return;
        ctx = _cardKeys[id]?.currentContext;
        if (ctx != null) break;
        final position = _scroll.position;
        if (position.pixels >= position.maxScrollExtent) break;
        _scroll.jumpTo(
          (position.pixels + position.viewportDimension * 0.8).clamp(0.0, position.maxScrollExtent),
        );
      }
    }
    if (ctx == null) return;
    if (!mounted) return;
    // ignore: use_build_context_synchronously - guarded by the mounted check above
    Scrollable.ensureVisible(ctx, duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
  }

  void _confirm(String speakerId) {
    final personId = c.recognizer.guessOf(speakerId);
    final name = personId == null ? null : c.family.person(personId)?.name;
    c.confirmSpeaker(speakerId);
    if (name == null) return;
    // ✓ folded this speaker into one already confirmed as them: nothing of its own to undo.
    final mergedAway = c.speaker(speakerId)?.id != speakerId;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text('Named $name'),
        persist: false,
        duration: const Duration(seconds: 6),
        action: mergedAway ? null : SnackBarAction(label: 'Undo', onPressed: () => c.undoSpeaker(speakerId)),
      ));
  }

  Widget? _promptFor(String speakerId, Speaker? speaker) {
    switch (c.recognizer.stateOf(speakerId)) {
      case RecognitionState.guess:
        final name = c.family.person(c.recognizer.guessOf(speakerId) ?? '')?.name;
        if (name == null) return null;
        return RecognitionPrompt.guess(
          name: name,
          colorIndex: speaker?.colorIndex ?? 0,
          onYes: () => _confirm(speakerId),
          onNo: () => c.rejectSpeaker(speakerId),
          onMic: () => c.listenForAnswer(speakerId),
          listening: _listeningFor(speakerId),
        );
      case RecognitionState.whoIsThis:
        if (speaker == null) return null;
        return RecognitionPrompt.whoIsThis(
          onOpen: () => showSpeakerEditor(context, c, speaker),
          onDismiss: () => c.dismissSpeaker(speakerId),
          onMic: () => c.listenForAnswer(speakerId),
          listening: _listeningFor(speakerId),
        );
      default:
        return null;
    }
  }

  /// 🎤 was tapped for this prompt and the answer window is still open.
  bool _listeningFor(String speakerId) =>
      c.recognizer.answerMode == AnswerMode.anyVoice && c.recognizer.answerSpeakerId == speakerId;

  void _openSettings() => SettingsScreen.open(context, c);

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final sidePadding = width >= 900 ? 48.0 : (width >= 600 ? 40.0 : 16.0);
    return CallbackShortcuts(
      bindings: {
        // Desktop: Space starts/stops listening (text fields keep their own Space).
        const SingleActivator(LogicalKeyboardKey.space): c.toggleListening,
        const SingleActivator(LogicalKeyboardKey.comma, control: true): _openSettings,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: AppColors.background,
          body: ListenableBuilder(
            listenable: Listenable.merge([c, c.settings]),
            builder: (context, _) {
              if (c.settings.faceToFace) {
                return FaceToFaceView(
                  controller: c,
                  onFix: (u) => FixScreen.open(context, c, u),
                  errorBanner: c.errorMessage == null ? null : _errorBanner(c.errorMessage!),
                );
              }
              final screenHeight = MediaQuery.sizeOf(context).height;
              final bannerShowing = c.errorMessage != null;
              // On a phone the lines need the room: a long one would push its own name and
              // buttons off the top.
              final phoneWithLines =
                  MediaQuery.sizeOf(context).width < 600 && c.utterances.isNotEmpty;
              final share = phoneWithLines
                  ? 0.21
                  : (bannerShowing || c.recognizer.activePrompt != null || c.showMeVoiceTip)
                      ? 0.30
                      : 0.40;
              final stageHeight = (share * screenHeight).clamp(170.0, 340.0);
              return Column(
                children: [
                  _TopBar(controller: c, onSettings: _openSettings, sidePadding: sidePadding),
                  AnimatedSize(
                    duration: const Duration(milliseconds: 250),
                    curve: Curves.easeInOut,
                    alignment: Alignment.topCenter,
                    child: bannerShowing
                        ? Padding(
                            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                            child: ContentWidth(child: _errorBanner(c.errorMessage!)),
                          )
                        : const SizedBox(width: double.infinity),
                  ),
                  Expanded(child: _transcript(sidePadding)),
                  _meVoiceTip(),
                  _confirmRow(),
                  _controls(stageHeight),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  // MARK: Error banner

  Widget _errorBanner(String message) {
    String? label;
    VoidCallback? action;
    String? secondaryLabel;
    VoidCallback? secondary;
    switch (c.errorAction) {
      case TranslatorErrorAction.openSettingsApp:
        if (widget.actions.canOpenMicrophoneSettings) {
          label = widget.actions.microphoneSettingsLabel;
          action = () => widget.actions.openMicrophoneSettings();
          secondaryLabel = 'Try again';
          secondary = c.start;
        } else {
          label = 'Try again';
          action = c.start;
        }
      case null:
        break;
    }
    return ErrorBanner(
      message: message,
      actionLabel: label,
      onAction: action,
      secondaryLabel: secondaryLabel,
      onSecondary: secondary,
      onDismiss: c.dismissError,
    );
  }

  // MARK: Transcript

  Widget _transcript(double sidePadding) {
    final utterances = c.utterances;
    final active = c.recognizer.activePrompt;
    final awaiting = c.recognizer.awaiting;
    final firstOf = <String, int>{};
    for (final u in utterances) {
      final id = c.speaker(u.speakerId)?.id;
      if (id != null) firstOf.putIfAbsent(id, () => u.id);
    }
    _cardKeys.removeWhere((id, _) => !awaiting.contains(id));
    // Item 0 is the bottom: the translating row, then the lines newest to oldest.
    final showPending = c.pendingCount > 0;
    final first = showPending ? 1 : 0; // index of the newest line
    final last = utterances.length - 1;
    final empty = c.isLoaded && utterances.isEmpty && !showPending;
    final list = Scrollbar(
        controller: _scroll,
        child: Align(
          alignment: Alignment.topLeft,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 1000 + 2 * sidePadding),
            child: ListView.builder(
              controller: _scroll,
              reverse: true,
              shrinkWrap: true,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: EdgeInsets.symmetric(horizontal: sidePadding, vertical: 14),
              itemCount: empty ? 1 : utterances.length + first,
              // A line keeps its state when a new one arrives below it.
              findChildIndexCallback: (key) {
                final i = utterances.lastIndexWhere((u) => key == ValueKey(u.id));
                return i < 0 ? null : last - i + first;
              },
              itemBuilder: (context, index) {
                if (empty) return const _EmptyState();
                if (index < first) return TranslatingRow(count: c.pendingCount, words: c.partialEnglish);
                final i = last - (index - first);
                return _card(utterances[i], firstOf, active, newest: i == last);
              },
            ),
          ),
        ),
    );
    return Stack(
      children: [
        Positioned.fill(child: list),
        // The lowest lines fade into the background.
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: 24,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0x0008262B), AppColors.background],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _card(Utterance u, Map<String, int> firstOf, String? active, {required bool newest}) {
    final speaker = c.speaker(u.speakerId);
    final id = speaker?.id;
    final isFirst = id != null && firstOf[id] == u.id;
    final isActive = isFirst && id == active;
    final awaitingThis = id != null && c.recognizer.awaiting.contains(id);
    return Padding(
      key: ValueKey(u.id),
      padding: const EdgeInsets.only(bottom: 14),
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          _FadeIn(
            animate: newest,
            child: KeyedSubtree(
              key: isFirst && awaitingThis ? _cardKey(id) : null,
              child: UtteranceCard(
                utterance: u,
                speaker: speaker,
                showKhmer: c.settings.showKhmer,
                newest: newest,
                unconfirmed: awaitingThis && id != active,
                prompt: isActive ? _promptFor(id, speaker) : null,
                onTapSpeaker: (s) => showSpeakerEditor(context, c, s),
                onPlay: c.canPlay(u) ? () => c.togglePlay(u) : null,
                playing: c.playingUtteranceId == u.id,
                onMore: () => _lineActions(u, speaker),
                onFix: () => FixScreen.open(context, c, u),
              ),
            ),
          ),
          Positioned(
            top: 0,
            left: 0,
            child: SizedBox.shrink(key: newest ? _newestTop : null),
          ),
        ],
      ),
    );
  }

  /// The ⋮ on a line: delete it (with Undo) or change who said it.
  void _lineActions(Utterance u, Speaker? speaker) {
    final c = this.c;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.background,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // First action: correct this line's words.
            ListTile(
              leading: const Icon(Icons.edit_rounded),
              title: const Text('Fix this line'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                FixScreen.open(context, c, u);
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded),
              title: const Text('Delete message'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                final removed = c.deleteUtterance(u.id);
                if (removed == null) return;
                final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
                messenger.showSnackBar(
                  SnackBar(
                    content: const Text('Message deleted'),
                    persist: false,
                    duration: const Duration(seconds: 6),
                    action: SnackBarAction(
                      label: 'Undo',
                      onPressed: () => c.restoreUtterance(removed),
                    ),
                  ),
                );
              },
            ),
            if (speaker != null)
              ListTile(
                leading: const Icon(Icons.person_outline_rounded),
                title: const Text('Change speaker'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  showSpeakerEditor(context, c, speaker);
                },
              ),
          ],
        ),
      ),
    );
  }

  /// Once per install, at the first question that could have been asked aloud.
  Widget _meVoiceTip() {
    if (!c.showMeVoiceTip || c.recognizer.awaiting.isEmpty) return const SizedBox.shrink();
    return Material(
      color: AppColors.background,
      child: InkWell(
        onTap: () {
          c.dismissMeVoiceTip();
          _openSettings();
        },
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: Center(
              child: Text(
                'Teach the app your voice to answer out loud',
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: AppColors.secondaryText, fontSize: 14),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _confirmRow() {
    final n = c.recognizer.awaiting.length;
    if (n == 0) return const SizedBox.shrink();
    return Material(
      color: AppColors.background,
      child: InkWell(
        onTap: _scrollToPrompt,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Center(
            child: Text(
              n == 1 ? '1 person to confirm ›' : '$n people to confirm ›',
              style: const TextStyle(color: AppColors.accent, fontSize: 16, fontWeight: FontWeight.w600),
            ),
          ),
        ),
      ),
    );
  }

  // MARK: Controls

  Widget _controls(double stageHeight) {
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TempleStage(
            level: c.levelListenable,
            active: c.isListening,
            height: stageHeight,
            child: ListenButton(
              isListening: c.isListening,
              level: c.levelListenable,
              isHearingSpeech: c.isHearingSpeech,
              isBusy: c.isStarting,
              onPressed: c.toggleListening,
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Semantics(
              liveRegion: true,
              child: Text(
                c.statusText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: AppColors.secondaryText,
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
          if (isDesktopPlatform)
            const Padding(
              padding: EdgeInsets.only(top: 2, bottom: 8),
              child: Text('Space to start / stop',
                  style: TextStyle(color: AppColors.tertiaryText, fontSize: 12)),
            )
          else
            const SizedBox(height: 8),
        ],
      ),
    );
  }
}

// MARK: - Top bar

class _TopBar extends StatelessWidget {
  const _TopBar({required this.controller, required this.onSettings, required this.sidePadding});

  final TranslatorController controller;
  final VoidCallback onSettings;

  /// Side padding: 48 on wide windows, 40 on medium, 16 on phones.
  final double sidePadding;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final route = c.route;
    final s = c.settings;

    // The route line under the app name: only with headphones.
    String? routeLine;
    if (route.kind == RouteKind.headphones) {
      final subtitle = switch ((s.speakAloud, s.khmerWithHeadphones)) {
        (true, true) => 'English in your ears, Khmer out loud',
        (true, false) => 'English in your ears, Khmer on screen only',
        (false, true) => 'Khmer spoken out loud',
        (false, false) => 'Voice is off — translations shown only',
      };
      // speakAloud off but the tablet speaker allowed: English is spoken out loud.
      final effective = !s.speakAloud && s.speakOnSpeaker
          ? (s.khmerWithHeadphones
              ? 'Translations spoken out loud'
              : 'English spoken out loud')
          : subtitle;
      routeLine = '${route.name} · $effective';
    }
    // Desktop (route unknown) keeps the subtitle line under the app name.
    final subtitle = route.kind == RouteKind.unknown
        ? (s.speakAloud
            ? 'Translations read aloud · listening pauses while it talks'
            : 'Voice is off — translations shown only')
        : null;

    final hasTranscript = c.utterances.isNotEmpty;
    return Container(
      color: Colors.transparent,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(sidePadding, 6, sidePadding - 8, 6),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  container: true,
                  label: 'Khmer Translator',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Shrinks to fit: a narrow phone still shows both names whole.
                      const FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            Text(
                              'English',
                              style: TextStyle(
                                  fontFamily: AppFonts.display, color: AppColors.text, fontSize: 27),
                            ),
                            SizedBox(width: 10),
                            Text(
                              '\u1781\u17d2\u1798\u17c2\u179a',
                              style: TextStyle(
                                  fontFamily: AppFonts.khmerTitle, color: AppColors.accent, fontSize: 21),
                            ),
                          ],
                        ),
                      ),
                      if (routeLine != null) ...[
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            const Icon(Icons.headphones_rounded, size: 13, color: AppColors.secondaryText),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                routeLine,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: AppColors.secondaryText, fontSize: 13),
                              ),
                            ),
                          ],
                        ),
                      ],
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: AppColors.secondaryText, fontSize: 12.5),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: 'Face-to-face view',
                iconSize: 22,
                color: AppColors.text,
                icon: const Icon(Icons.people_alt_outlined),
                onPressed: () => s.faceToFace = true,
              ),
              if (hasTranscript && isDesktopPlatform)
                IconButton(
                  tooltip: 'Copy transcript',
                  iconSize: 22,
                  color: AppColors.text,
                  icon: const Icon(Icons.copy_rounded),
                  onPressed: () => copyTranscript(context, c.transcriptText),
                ),
              if (hasTranscript && !isDesktopPlatform)
                Builder(
                  builder: (buttonContext) => IconButton(
                    tooltip: 'Share transcript',
                    iconSize: 22,
                    color: AppColors.text,
                    icon: const Icon(Icons.ios_share_rounded),
                    onPressed: () => shareTranscript(buttonContext, c.transcriptText),
                  ),
                ),
              if (!isDesktopPlatform)
                Builder(builder: (context) {
                  final khmerAloud = route.isHeadphones;
                  return Tooltip(
                    message: khmerAloud
                        ? 'Speak Khmer translations on the speaker'
                        : 'Read every translation aloud on the speaker',
                    child: MergeSemantics(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 48),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // Narrow screens keep the switch alone; the tooltip explains it.
                            if (MediaQuery.sizeOf(context).width >= 480) ...[
                              Text(
                                khmerAloud ? 'Khmer aloud' : 'Read aloud',
                                style: const TextStyle(color: AppColors.secondaryText, fontSize: 15),
                              ),
                              const SizedBox(width: 6),
                            ],
                            Switch(
                              value: khmerAloud ? s.khmerWithHeadphones : s.speakOnSpeaker,
                              onChanged: (v) => khmerAloud
                                  ? s.khmerWithHeadphones = v
                                  : s.speakOnSpeaker = v,
                              padding: EdgeInsets.zero,
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }),
              IconButton(
                tooltip: 'Settings',
                iconSize: 24,
                color: AppColors.text,
                icon: const Icon(Icons.tune_rounded),
                onPressed: onSettings,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// MARK: - Empty state

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final headline = isDesktopPlatform
        ? 'Click the button and start talking.'
        : 'Tap the button and start talking.';
    const detail = 'Khmer turns into English, and English into Khmer. Everything stays on this device.';
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 70, 4, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            headline,
            textAlign: TextAlign.left,
            style: TextStyle(
                fontFamily: AppFonts.display,
                color: AppColors.text,
                fontSize: width < 600 ? 28 : 40,
                height: 1.2),
          ),
          const SizedBox(height: 16),
          Text(
            detail,
            style: const TextStyle(color: AppColors.secondaryText, fontSize: 18, height: 1.35),
          ),
        ],
      ),
    );
  }
}

/// Fades and slides a new transcript card in once. With [animate] false (an older
/// line built while scrolling) it starts fully visible.
class _FadeIn extends StatefulWidget {
  const _FadeIn({required this.animate, required this.child});
  final bool animate;
  final Widget child;

  @override
  State<_FadeIn> createState() => _FadeInState();
}

class _FadeInState extends State<_FadeIn> {
  late final bool _animate = widget.animate;

  @override
  Widget build(BuildContext context) {
    if (!_animate) return widget.child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(offset: Offset(0, (1 - t) * 16), child: child),
      ),
      child: widget.child,
    );
  }
}
