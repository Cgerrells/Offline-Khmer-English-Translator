import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../ai/speaker_registry.dart';
import '../app/translator_controller.dart';
import '../storage/family_store.dart';
import 'learned_screen.dart';
import 'share.dart';
import 'theme.dart';
import 'widgets.dart' show SpeakerChip;

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.controller});

  final TranslatorController controller;

  static Future<void> open(BuildContext context, TranslatorController controller) {
    return Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => SettingsScreen(controller: controller)),
    );
  }

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _copied = false;
  bool _teachFailed = false;

  TranslatorController get c => widget.controller;

  Future<void> _confirmClear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.card,
        title: const Text('Clear the conversation?'),
        content: const Text(
          'This deletes the saved conversation. Saved family names, voices and your fixes are kept.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: AppColors.listening),
            child: const Text('Clear conversation'),
          ),
        ],
      ),
    );
    if (ok == true) c.clearConversation();
  }

  Future<void> _confirmRemoveUnnamed() async {
    final unnamed = c.unnamedSpeakers;
    if (unnamed.isEmpty) return;
    final messages = unnamed.fold<int>(0, (sum, s) => sum + c.lineCount(s.id));
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.card,
        title: const Text('Remove unnamed speakers?'),
        content: Text(
          'This deletes ${unnamed.length} unnamed ${unnamed.length == 1 ? 'speaker' : 'speakers'} '
          'and their $messages ${messages == 1 ? 'message' : 'messages'}.',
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
    if (ok == true) c.removeUnnamedSpeakers();
  }

  Future<void> _teachMyVoice() async {
    setState(() => _teachFailed = false);
    final ok = await c.teachMyVoice();
    if (mounted) setState(() => _teachFailed = !ok);
  }

  Future<void> _renamePerson(SavedPerson person) async {
    final name = await showDialog<String>(
      context: context,
      builder: (context) => _RenameDialog(initial: person.name),
    );
    final trimmed = name?.trim() ?? '';
    if (trimmed.isEmpty) return;
    await c.renamePerson(person.id, trimmed);
  }

  Future<bool> _confirmDestructive({required String title, required String message, required String action}) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.card,
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: AppColors.listening),
            child: Text(action),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _confirmDeletePerson(SavedPerson person) async {
    final ok = await _confirmDestructive(
      title: 'Delete ${person.name}?',
      message: "The app will no longer recognise ${person.name}'s voice.",
      action: 'Delete',
    );
    if (ok) await c.deletePerson(person.id);
  }

  Future<void> _confirmForgetAll() async {
    final ok = await _confirmDestructive(
      title: 'Forget all saved voices?',
      message: 'This removes every saved name and voice sample from this device.',
      action: 'Forget all voices',
    );
    if (ok) await c.forgetAllPeople();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings', style: TextStyle(fontWeight: FontWeight.w600)),
        automaticallyImplyLeading: false,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).maybePop(),
            child: const Text('Done', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: ListenableBuilder(
        listenable: Listenable.merge([c, c.settings]),
        builder: (context, _) => ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            ContentBox(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _voiceSection(),
                  _listeningSection(),
                  _displaySection(),
                  _familySection(),
                  _conversationSection(),
                  _aboutSection(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // MARK: Sections

  Widget _voiceSection() {
    final s = c.settings;
    final speak = s.speakAloud;
    final speedOn = speak || s.speakOnSpeaker || s.speakFaceToFace || (!isDesktopPlatform && s.khmerWithHeadphones);
    final footer = isDesktopPlatform
        ? 'Translations are read aloud through the computer\'s audio output. While it talks, the app '
            'stops listening so it doesn\'t translate itself — use headphones for nonstop listening.'
        : 'With headphones, English is spoken in your ears and Khmer on the speaker, so the '
            'others can hear it. Without headphones, the face-to-face view speaks out loud '
            'and the regular screen stays silent, unless you change it here. While it speaks, the microphone pauses so the app '
            'doesn\'t translate itself.';
    return _Section(
      header: 'Voice',
      footer: footer,
      children: [
        SwitchListTile(
          title: Text(isDesktopPlatform ? 'Speak translations' : 'Speak English in my earbuds'),
          value: speak,
          onChanged: (v) {
            s.speakAloud = v;
            if (!v) c.stopSpeaking();
          },
        ),
        SwitchListTile(
          title: const Text('Say who is speaking'),
          value: s.announceSpeaker,
          onChanged: speedOn ? (v) => s.announceSpeaker = v : null,
        ),
        if (!isDesktopPlatform)
          SwitchListTile(
            title: const Text('Speak out loud on the regular screen'),
            value: s.speakOnSpeaker,
            onChanged: (v) => s.speakOnSpeaker = v,
          ),
        if (!isDesktopPlatform)
          SwitchListTile(
            title: const Text('Speak out loud in the face-to-face view'),
            value: s.speakFaceToFace,
            onChanged: (v) => s.speakFaceToFace = v,
          ),
        if (!isDesktopPlatform)
          SwitchListTile(
            title: const Text('With headphones, speak Khmer on the speaker'),
            value: s.khmerWithHeadphones,
            onChanged: (v) => s.khmerWithHeadphones = v,
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Text('Speaking speed',
              style: TextStyle(color: speedOn ? AppColors.text : AppColors.tertiaryText, fontSize: 16)),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: Row(
            children: [
              Icon(Icons.slow_motion_video_rounded,
                  color: AppColors.secondaryText.withValues(alpha: speedOn ? 1 : 0.4), size: 20),
              Expanded(
                child: Slider(
                  value: s.speechRate,
                  onChanged: speedOn ? (v) => s.speechRate = v : null,
                  semanticFormatterCallback: (v) => v < 0.4
                      ? 'Slow'
                      : v > 0.6
                          ? 'Fast'
                          : 'Normal',
                ),
              ),
              Icon(Icons.speed_rounded, color: AppColors.secondaryText.withValues(alpha: speedOn ? 1 : 0.4), size: 20),
            ],
          ),
        ),
      ],
    );
  }

  Widget _listeningSection() {
    final s = c.settings;
    return _Section(
      header: 'Listening',
      footer: 'Lower it in noisy places (markets, traffic); raise it if quiet voices are missed.',
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text('Microphone sensitivity', style: TextStyle(color: AppColors.text, fontSize: 16)),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Row(
            children: [
              const Text('Loud only', style: TextStyle(color: AppColors.secondaryText, fontSize: 12)),
              Expanded(child: Slider(value: s.sensitivity, onChanged: (v) => s.sensitivity = v)),
              const Text('Quiet too', style: TextStyle(color: AppColors.secondaryText, fontSize: 12)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _displaySection() {
    final s = c.settings;
    return _Section(
      header: 'Display',
      children: [
        SwitchListTile(
          title: const Text('Show Khmer text'),
          value: s.showKhmer,
          onChanged: (v) => s.showKhmer = v,
        ),
        SwitchListTile(
          title: const Text('Face-to-face view'),
          subtitle: const Text(
              'For two people across a table: each side gets its own half and talk button.'),
          value: s.faceToFace,
          onChanged: (v) => s.faceToFace = v,
        ),
      ],
    );
  }

  Widget _familySection() {
    final people = c.family.people;
    final hasMe = c.family.me != null;
    final teaching = c.isTeaching;
    return _Section(
      header: 'Family',
      footer: 'Names and voice samples never go online. '
          'They stay on this device, and in any backup you copy to your own computer.',
      children: [
        ListTile(
          enabled: !teaching && !c.isListening,
          leading: Icon(teaching ? Icons.graphic_eq_rounded : Icons.record_voice_over_rounded),
          title: Text(teaching
              ? 'Listening — talk now…'
              : hasMe
                  ? 'Re-teach my voice'
                  : 'Teach my voice'),
          subtitle: c.isListening && !teaching ? const Text('Stop listening first') : null,
          onTap: _teachMyVoice,
        ),
        if (hasMe && !teaching)
          ListTile(
            leading: const Icon(Icons.voice_over_off_rounded),
            title: const Text('Remove my voice'),
            onTap: () {
              setState(() => _teachFailed = false);
              c.removeMeVoice();
            },
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Text(
            _teachFailed
                ? "Didn't hear enough speech. Talk normally in English for about 5 seconds."
                : 'Talk normally in English for about 5 seconds.',
            style: const TextStyle(color: AppColors.tertiaryText, fontSize: 13, height: 1.35),
          ),
        ),
        const Divider(height: 1),
        if (people.isEmpty)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('Name someone in a conversation to remember them.',
                style: TextStyle(color: AppColors.secondaryText, fontSize: 15)),
          ),
        for (var i = 0; i < people.length; i++)
          ListTile(
            key: ValueKey('family-${people[i].id}'),
            minVerticalPadding: 8,
            onTap: () => _renamePerson(people[i]),
            title: Align(
              alignment: Alignment.centerLeft,
              child: SpeakerChip(name: people[i].name, colorIndex: i % SpeakerRegistry.paletteSize),
            ),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 4, left: 4),
              child: Text('Last heard ${_relativeTime(people[i].lastHeard)}'),
            ),
            trailing: IconButton(
              tooltip: 'Delete ${people[i].name}',
              icon: const Icon(Icons.delete_outline_rounded),
              onPressed: () => _confirmDeletePerson(people[i]),
            ),
          ),
        if (people.isNotEmpty)
          ListTile(
            iconColor: AppColors.listening,
            textColor: AppColors.listening,
            leading: const Icon(Icons.delete_sweep_outlined),
            title: const Text('Forget all voices'),
            onTap: _confirmForgetAll,
          ),
      ],
    );
  }

  static String _relativeTime(DateTime t) {
    final d = DateTime.now().difference(t);
    String n(int v, String unit) => '$v $unit${v == 1 ? '' : 's'} ago';
    if (d.inMinutes < 1) return 'just now';
    if (d.inHours < 1) return n(d.inMinutes, 'minute');
    if (d.inDays < 1) return n(d.inHours, 'hour');
    if (d.inDays < 30) return n(d.inDays, 'day');
    if (d.inDays < 365) return n(d.inDays ~/ 30, 'month');
    return n(d.inDays ~/ 365, 'year');
  }

  Widget _aboutSection() {
    return _Section(
      header: 'About',
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text('Speech recognition', style: TextStyle(color: AppColors.text, fontSize: 15)),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Text(
            'Khmer: Sota ASR Khmer by Ing Muyleang (muyleanging). Used with permission.\n'
            'Khmer, second check: Krama ASR v3 by Nukthean (Apache 2.0).\n'
            'English: Parakeet TDT-CTC 110M by NVIDIA (CC-BY 4.0), converted by k2-fsa.\n'
            'English word list: FrequencyWords by Hermit Dave (CC BY-SA 4.0, from OpenSubtitles), shortened.\n'
            'Language detection: Whisper tiny by OpenAI (MIT).\n'
            'Voice detection: Silero VAD by the Silero Team (MIT).\n'
            'Two speakers: pyannote segmentation 3.0 by pyannote (MIT) works out who talks when; '
            'our own voice separation, trained for this app on Khmer and English speech from '
            'DDD-Cambodia (Digital Divide Data / KrorngAI, CC BY-SA 4.0), OpenSLR 42 (Google, '
            'CC BY-SA 4.0), FLEURS (Google, CC BY 4.0) and LibriSpeech (CC BY 4.0).',
            style: TextStyle(color: AppColors.secondaryText, fontSize: 13, height: 1.35),
          ),
        ),
        const Divider(height: 1),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text('Translation', style: TextStyle(color: AppColors.text, fontSize: 15)),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Text(
            'NLLB-200 distilled 600M by Meta (CC-BY-NC 4.0), ONNX conversion by Xenova. '
            'Further trained for this app on everyday Khmer and English from OpenSubtitles '
            '(opensubtitles.org), TED2020, TICO-19, GlobalVoices, QED, CCAligned, NLLB and Wikimedia, '
            'collected by OPUS, and on transcripts from the DDD-Cambodia speech corpus by Digital Divide '
            'Data (CC BY-SA 4.0), with English by TranslateKH. '
            'Hy-MT3-1.8B by Tencent (Apache-2.0) taught it, and on fast phones translates Khmer to '
            'English, run with llama.cpp by ggml.org (MIT).',
            style: TextStyle(color: AppColors.secondaryText, fontSize: 13, height: 1.35),
          ),
        ),
        const Divider(height: 1),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text('Voice matching', style: TextStyle(color: AppColors.text, fontSize: 15)),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Text(
            '3D-Speaker CAM++ by Alibaba, run with sherpa-onnx by k2-fsa (both Apache-2.0).',
            style: TextStyle(color: AppColors.secondaryText, fontSize: 13, height: 1.35),
          ),
        ),
        const Divider(height: 1),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text('Voices', style: TextStyle(color: AppColors.text, fontSize: 15)),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Text(
            'Khmer: khmer-tts-female-v2 by sengtha (CC BY-SA 4.0), trained on the DDD-Cambodia corpus, '
            'converted for this app.\n'
            'English: Piper "kristin" (public domain LibriVox recordings).\n'
            'eSpeak NG (GPL v3).',
            style: TextStyle(color: AppColors.secondaryText, fontSize: 13, height: 1.35),
          ),
        ),
        const Divider(height: 1),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Text('Model runtime', style: TextStyle(color: AppColors.text, fontSize: 15)),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Text(
            'ONNX Runtime by Microsoft, flutter_onnxruntime by masic.ai.\n'
            'This app is free software under the GNU GPL v3. Its source code is on the '
            'project page: github.com/Cgerrells/Offline-Khmer-English-Translator',
            style: TextStyle(color: AppColors.secondaryText, fontSize: 13, height: 1.35),
          ),
        ),
        const Divider(height: 1),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text('Fonts', style: TextStyle(color: AppColors.text, fontSize: 15)),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Text(
            'Outfit, Kantumruy Pro, Bodoni Moda and Moul (SIL Open Font License).',
            style: TextStyle(color: AppColors.secondaryText, fontSize: 13, height: 1.35),
          ),
        ),
      ],
    );
  }

  Widget _conversationSection() {
    final empty = c.utterances.isEmpty;
    return _Section(
      header: 'Conversation',
      children: [
        if (c.recordings != null)
          SwitchListTile(
            title: const Text('Keep the sound of each line'),
            subtitle: const Text(
              'For testing. Tell people when this is on. The sound stays on this device, '
              'where a computer connected by USB can copy it, until you clear the conversation.',
            ),
            value: c.settings.keepSound,
            onChanged: (v) => c.settings.keepSound = v,
          ),
        if (!isDesktopPlatform)
          Builder(
          builder: (tileContext) => ListTile(
            enabled: !empty,
            leading: const Icon(Icons.ios_share_rounded),
            title: const Text('Share transcript'),
            onTap: () => shareTranscript(tileContext, c.transcriptText),
          ),
        ),
        ListTile(
          enabled: !empty,
          leading: Icon(_copied ? Icons.check_rounded : Icons.copy_rounded),
          title: Text(_copied ? 'Copied' : 'Copy transcript'),
          onTap: () async {
            await Clipboard.setData(ClipboardData(text: c.transcriptText));
            if (mounted) setState(() => _copied = true);
          },
        ),
        if (c.corrections != null)
          ListTile(
            leading: const Icon(Icons.school_rounded),
            title: const Text("What I've learned"),
            subtitle: Text(
              () {
                final n = c.corrections!.all.length;
                return n == 1 ? '1 fix' : '$n fixes';
              }(),
            ),
            onTap: () => LearnedScreen.open(context, c.corrections!),
          ),
        ListTile(
          enabled: !(empty && c.allSpeakers.every((s) => s.id == c.speakers.meSpeakerId)),
          iconColor: AppColors.listening,
          textColor: AppColors.listening,
          leading: const Icon(Icons.delete_outline_rounded),
          title: const Text('Clear conversation'),
          subtitle: const Text('Saved on this device until you clear it.'),
          onTap: _confirmClear,
        ),
        ListTile(
          enabled: c.unnamedSpeakers.isNotEmpty,
          iconColor: AppColors.listening,
          textColor: AppColors.listening,
          leading: const Icon(Icons.person_remove_rounded),
          title: const Text('Remove unnamed speakers'),
          onTap: _confirmRemoveUnnamed,
        ),
      ],
    );
  }
}

/// Centered, width-limited column for wide windows.
class ContentBox extends StatelessWidget {
  const ContentBox({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 640), child: child),
    );
  }
}

/// iOS-Form-like grouped section: small caps header, rounded card, grey footer.
class _Section extends StatelessWidget {
  const _Section({required this.header, required this.children, this.footer});

  final String header;
  final String? footer;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              header.toUpperCase(),
              style: const TextStyle(
                color: AppColors.secondaryText,
                fontSize: 13,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.4,
              ),
            ),
          ),
          Container(
            decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(14)),
            clipBehavior: Clip.antiAlias,
            child: Material(
              type: MaterialType.transparency,
              child: ListTileTheme(
                data: const ListTileThemeData(
                  textColor: AppColors.text,
                  iconColor: AppColors.secondaryText,
                ),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
              ),
            ),
          ),
          if (footer != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Text(footer!, style: const TextStyle(color: AppColors.tertiaryText, fontSize: 13, height: 1.35)),
            ),
        ],
      ),
    );
  }
}

/// Owns its text controller so it is disposed only after the dialog's exit animation.
class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.initial});
  final String initial;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppColors.card,
      title: const Text('Rename'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textCapitalization: TextCapitalization.words,
        style: const TextStyle(color: AppColors.text),
        onSubmitted: (v) => Navigator.pop(context, v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        TextButton(onPressed: () => Navigator.pop(context, _controller.text), child: const Text('Save')),
      ],
    );
  }
}
