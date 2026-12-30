import 'package:material_ui/material_ui.dart';

import '../ai/speaker_registry.dart';
import '../app/family_recognizer.dart';
import '../app/translator_controller.dart';
import '../storage/family_store.dart';
import 'theme.dart';
import 'widgets.dart';

/// Rename a speaker or merge it into another ("Same person as…").
/// A bottom sheet on phones, a dialog on desktop.
Future<void> showSpeakerEditor(BuildContext context, TranslatorController controller, Speaker speaker) {
  final wide = MediaQuery.sizeOf(context).width >= 700 || isDesktopPlatform;
  if (wide) {
    return showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        backgroundColor: AppColors.background,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480, maxHeight: 640),
          child: SpeakerEditSheet(controller: controller, speaker: speaker),
        ),
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: AppColors.background,
    builder: (context) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SpeakerEditSheet(controller: controller, speaker: speaker),
    ),
  );
}

class SpeakerEditSheet extends StatefulWidget {
  const SpeakerEditSheet({super.key, required this.controller, required this.speaker});

  final TranslatorController controller;
  final Speaker speaker;

  @override
  State<SpeakerEditSheet> createState() => _SpeakerEditSheetState();
}

class _SpeakerEditSheetState extends State<SpeakerEditSheet> {
  late final TextEditingController _name = TextEditingController(text: widget.speaker.name);
  bool _remember = true;
  bool _showAll = false;

  static const _collapsedCount = 5;

  bool get _canRemember => widget.speaker.referenceSamples.length >= FamilyRecognizer.minRememberSamples;

  /// Saved people no live speaker is linked to: the current guess first, then most recent.
  List<SavedPerson> _candidates() {
    final c = widget.controller;
    final guessId = c.recognizer.guessOf(widget.speaker.id);
    final free = [
      for (final p in c.family.people)
        if (c.speakers.speakerForPerson(p.id) == null) p,
    ];
    final i = free.indexWhere((p) => p.id == guessId);
    if (i > 0) free.insert(0, free.removeAt(i));
    return free;
  }

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(() {}));
    widget.controller.recognizer.clearNameFieldAnswer(); // nothing left over from an earlier sheet
    widget.controller.recognizer.nameFieldAnswer.addListener(_spokenName);
  }

  @override
  void dispose() {
    final controller = widget.controller;
    final id = widget.speaker.id;
    controller.recognizer.nameFieldAnswer.removeListener(_spokenName);
    // The field's 🎤 window closes with the sheet, or it would swallow the next line said.
    // Not during unmount: closing notifies listeners that are being rebuilt.
    Future<void>.microtask(() {
      controller.cancelAnswerWindow(speakerId: id, nameFieldOnly: true);
      controller.recognizer.clearNameFieldAnswer();
    });
    _name.dispose();
    super.dispose();
  }

  /// A name said after tapping the field's 🎤 fills the field (still editable before Save).
  void _spokenName() {
    final recognizer = widget.controller.recognizer;
    final name = recognizer.nameFieldAnswer.value;
    if (name == null) return;
    recognizer.clearNameFieldAnswer();
    _name.value = TextEditingValue(text: name, selection: TextSelection.collapsed(offset: name.length));
  }

  void _save() {
    if (_name.text.trim().isEmpty) return;
    widget.controller.cancelAnswerWindow(speakerId: widget.speaker.id, nameFieldOnly: true);
    final linked = widget.speaker.personId != null;
    widget.controller.renameSpeaker(widget.speaker.id, _name.text, remember: !linked && _canRemember && _remember);
    Navigator.of(context).pop();
  }

  Future<void> _confirmRemove() async {
    final c = widget.controller;
    final speaker = widget.speaker;
    final count = c.lineCount(speaker.id);
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.card,
        title: Text('Remove ${speaker.name}?'),
        content: Text(
          count == 1 ? 'This deletes their 1 message from the conversation.' : 'This deletes their $count messages from the conversation.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: AppColors.listening),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    c.removeSpeaker(speaker.id);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final speaker = widget.speaker;
    final others = widget.controller.allSpeakers.where((s) => s.id != speaker.id).toList();
    const sectionHeader = TextStyle(
      color: AppColors.secondaryText,
      fontSize: 13,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.4,
    );
    const footer = TextStyle(color: AppColors.tertiaryText, fontSize: 13, height: 1.35);
    final linked = speaker.personId != null;
    final candidates = linked ? const <SavedPerson>[] : _candidates();
    final shown = _showAll ? candidates : candidates.take(_collapsedCount).toList();

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
              Expanded(
                child: Text(
                  speaker.name,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: AppColors.text, fontSize: 17, fontWeight: FontWeight.w600),
                ),
              ),
              TextButton(
                onPressed: _name.text.trim().isEmpty ? null : _save,
                child: const Text('Save', style: TextStyle(fontWeight: FontWeight.w700)),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (candidates.isNotEmpty) ...[
            const Text('THIS IS…', style: sectionHeader),
            const SizedBox(height: 8),
            Container(
              decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(14)),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  for (var i = 0; i < shown.length; i++) ...[
                    if (i > 0) const Divider(indent: 16),
                    Material(
                      type: MaterialType.transparency,
                      child: InkWell(
                        key: ValueKey('this-is-$i'),
                        onTap: () {
                          widget.controller.pickPerson(speaker.id, shown[i].id);
                          Navigator.of(context).pop();
                        },
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 48),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Text(
                                shown[i].name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: AppColors.text, fontSize: 16),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (!_showAll && candidates.length > _collapsedCount) ...[
                    const Divider(indent: 16),
                    Material(
                      type: MaterialType.transparency,
                      child: InkWell(
                        onTap: () => setState(() => _showAll = true),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 48),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Text(
                                'Show all ${candidates.length} ›',
                                style: const TextStyle(color: AppColors.secondaryText, fontSize: 16),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 24),
          ],
          const Text('NAME', style: sectionHeader),
          const SizedBox(height: 8),
          ListenableBuilder(
            listenable: widget.controller.recognizer,
            builder: (context, _) {
              final recognizer = widget.controller.recognizer;
              final listening =
                  recognizer.answerMode == AnswerMode.anyVoice && recognizer.answerSpeakerId == speaker.id;
              return TextField(
                controller: _name,
                autofocus: isDesktopPlatform,
                textCapitalization: TextCapitalization.words,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _save(),
                style: const TextStyle(color: AppColors.text, fontSize: 20),
                decoration: InputDecoration(
                  hintText: 'Name',
                  suffixIcon: AnswerMicButton(
                    tooltip: 'Say the name',
                    listening: listening,
                    onPressed: () => widget.controller.listenForAnswer(speaker.id, forNameField: speaker.id),
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 8),
          const Text('Used in the transcript and when announcing who is speaking.', style: footer),
          if (!linked && _canRemember)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Remember this voice', style: TextStyle(color: AppColors.text, fontSize: 16)),
              value: _remember,
              onChanged: (v) => setState(() => _remember = v),
            )
          else if (linked)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () {
                  widget.controller.undoSpeaker(speaker.id);
                  Navigator.of(context).pop();
                },
                style: TextButton.styleFrom(minimumSize: const Size(48, 48), padding: EdgeInsets.zero),
                child: Text('Not ${speaker.name} — unlink'),
              ),
            ),
          if (others.isNotEmpty) ...[
            const SizedBox(height: 24),
            const Text('MERGE', style: sectionHeader),
            const SizedBox(height: 8),
            Container(
              decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(14)),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  for (var i = 0; i < others.length; i++) ...[
                    if (i > 0) const Divider(indent: 16),
                    Material(
                      type: MaterialType.transparency,
                      child: InkWell(
                        onTap: () {
                          widget.controller.merge(speaker.id, others[i].id);
                          Navigator.of(context).pop();
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                          child: Row(
                            children: [
                              const Icon(Icons.merge_rounded, color: AppColors.secondaryText, size: 20),
                              const SizedBox(width: 10),
                              const Text('Same person as',
                                  style: TextStyle(color: AppColors.text, fontSize: 16)),
                              const SizedBox(width: 10),
                              Flexible(
                                child: SpeakerChip(name: others[i].name, colorIndex: others[i].colorIndex),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              "If the app split one person into two speakers, merge them. "
              "All of ${speaker.name}'s lines move to the other speaker.",
              style: footer,
            ),
          ],
          if (speaker.id != widget.controller.speakers.meSpeakerId) ...[
            const SizedBox(height: 24),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey('remove-speaker'),
                onPressed: _confirmRemove,
                style: TextButton.styleFrom(foregroundColor: AppColors.listening),
                icon: const Icon(Icons.delete_outline_rounded, size: 20),
                label: const Text('Remove speaker and their messages'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
