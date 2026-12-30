import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app/translator_controller.dart';
import 'theme.dart';

/// Lets a person correct one line in a few seconds: hear it again, type it,
/// and save the fix. Listening pauses while this screen is open.
class FixScreen extends StatefulWidget {
  const FixScreen({super.key, required this.controller, required this.utterance});

  final TranslatorController controller;
  final Utterance utterance;

  static Future<void> open(
      BuildContext context, TranslatorController controller, Utterance utterance) async {
    unawaited(controller.beginFix());
    try {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => FixScreen(controller: controller, utterance: utterance)),
      );
    } finally {
      await controller.endFix();
    }
  }

  @override
  State<FixScreen> createState() => _FixScreenState();
}

/// True when [text] holds at least one Khmer letter (U+1780 to U+17FF).
bool _hasKhmerLetter(String text) => RegExp('[\u1780-\u17FF]').hasMatch(text);

class _FixScreenState extends State<FixScreen> {
  late String _said = _real(widget.utterance.fromEnglish ? widget.utterance.english : widget.utterance.khmer);
  late String _meaning = _real(widget.utterance.fromEnglish ? widget.utterance.khmer : widget.utterance.english);
  late final String _originalSaid = _said;
  late final String _originalMeaning = _meaning;

  /// The language of the line. While the said box is empty and no meaning was
  /// given, the language is open and any result or typed text sets it.
  late bool _lineFromEnglish = widget.utterance.fromEnglish;

  /// True once the person gave a meaning on this screen; a said-box result
  /// then no longer replaces it.
  bool _meaningEdited = false;

  bool _busy = false;
  bool _remember = true;
  String? _message;
  String? _messageCard; // which card shows [message]
  String? _typing; // 'said', 'meaning' or null
  String? _sayingBox; // 'said', 'meaning' or null: which box's "Say it again" runs
  final TextEditingController _edit = TextEditingController();

  /// While the said box is empty and no meaning was given, the language is open.
  bool get _languageOpen => _said.trim().isEmpty && !_meaningEdited;

  /// The placeholder texts count as empty.
  static String _real(String text) =>
      text == TranslatorController.notUnderstoodCardText || text == TranslatorController.untranslatedCardText
          ? ''
          : text;

  @override
  void dispose() {
    _edit.dispose();
    super.dispose();
  }

  Future<void> _sayAgain({required bool saidBox}) async {
    final box = saidBox ? 'said' : 'meaning';
    setState(() {
      _sayingBox = box;
      _message = null;
    });
    final result = await widget.controller.sayAgain();
    if (!mounted) return;
    setState(() => _sayingBox = null);
    if (result == null) {
      final err = widget.controller.errorAction == TranslatorErrorAction.openSettingsApp
          ? widget.controller.errorMessage
          : null;
      setState(() {
        _message = err ?? "I didn't catch that. Please try again.";
        _messageCard = box;
      });
      return;
    }
    // The meaning is in the other language than the line.
    final lineFromEnglish = saidBox ? result.fromEnglish : !result.fromEnglish;
    if (!_languageOpen && lineFromEnglish != _lineFromEnglish) {
      setState(() {
        _message = result.fromEnglish
            ? 'That sounded like English. Please say it in Khmer.'
            : 'That sounded like Khmer. Please say it in English.';
        _messageCard = box;
      });
      return;
    }
    setState(() {
      _lineFromEnglish = lineFromEnglish;
      if (saidBox) {
        _said = result.said;
        if (!_meaningEdited) _meaning = result.meaning;
      } else {
        _meaning = result.said;
        _meaningEdited = true;
      }
    });
  }

  Future<void> _doneTyping() async {
    final text = _edit.text.trim();
    final box = _typing!;
    final saidBox = box == 'said';
    if (text.isEmpty) {
      setState(() {
        _message = 'Please type something first.';
        _messageCard = box;
      });
      return;
    }
    final typedFromEnglish = !_hasKhmerLetter(text);
    // The meaning is in the other language than the line.
    final lineFromEnglish = saidBox ? typedFromEnglish : !typedFromEnglish;
    if (!_languageOpen && lineFromEnglish != _lineFromEnglish) {
      setState(() {
        _message = typedFromEnglish
            ? 'That looks like English. Please type it in Khmer.'
            : 'That looks like Khmer. Please type it in English.';
        _messageCard = box;
      });
      return;
    }
    String? meaning;
    if (saidBox && !_meaningEdited) {
      setState(() => _busy = true);
      meaning = await widget.controller.translateForFix(text, fromEnglish: typedFromEnglish);
      if (!mounted) return;
      setState(() => _busy = false);
    }
    setState(() {
      _typing = null;
      _message = null;
      _lineFromEnglish = lineFromEnglish;
      if (saidBox) {
        _said = text;
        if (_meaningEdited) {
          // The given meaning stays as it is.
        } else if (meaning == null) {
          _meaning = '';
          _message = "I couldn't translate that. Please say or type what it means.";
          _messageCard = 'meaning';
        } else {
          _meaning = meaning;
        }
      } else {
        _meaning = text;
        _meaningEdited = true;
      }
    });
  }

  /// Closes the typing field and changes nothing.
  void _cancelTyping() {
    setState(() {
      _typing = null;
      _message = null;
    });
  }

  void _save() {
    final undo = widget.controller.applyFix(
      widget.utterance.id,
      said: _said.trim(),
      meaning: _meaning.trim(),
      fromEnglish: _lineFromEnglish,
      remember: _remember,
    );
    final messenger = ScaffoldMessenger.of(context);
    Navigator.of(context).pop();
    if (undo == null) return;
    messenger.showSnackBar(SnackBar(
      content: const Text('Fixed'),
      persist: false,
      duration: const Duration(seconds: 6),
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () => widget.controller.undoFix(undo),
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final saidLabel = _lineFromEnglish ? 'What they said (English)' : 'What they said (Khmer)';
    final meaningLabel = _lineFromEnglish ? 'What it means (Khmer)' : 'What it means (English)';
    final busy = _busy || _sayingBox != null;
    final typing = _typing;
    return Scaffold(
      appBar: AppBar(title: const Text('Fix the line')),
      body: AnimatedBuilder(
        animation: widget.controller,
        builder: (context, _) {
          return SingleChildScrollView(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _card(
                        title: saidLabel,
                        text: _said,
                        typing: typing == 'said',
                        busy: busy && typing != 'meaning',
                        saying: _sayingBox == 'said',
                        disabled: typing != null && typing != 'said',
                        hear: widget.controller.canHear(widget.utterance)
                            ? _hearButton(off: busy || typing != null)
                            : null,
                        message: _messageCard == 'said' ? _message : null,
                        onSayAgain: () => _sayAgain(saidBox: true),
                        onType: () => setState(() {
                          _typing = 'said';
                          _edit.text = _said;
                          _message = null;
                        }),
                      ),
                      const SizedBox(height: 12),
                      _card(
                        title: meaningLabel,
                        text: _meaning,
                        typing: typing == 'meaning',
                        busy: busy && typing != 'said',
                        saying: _sayingBox == 'meaning',
                        disabled: typing != null && typing != 'meaning',
                        hear: null,
                        message: _messageCard == 'meaning' ? _message : null,
                        onSayAgain: () => _sayAgain(saidBox: false),
                        onType: () => setState(() {
                          _typing = 'meaning';
                          _edit.text = _meaning;
                          _message = null;
                        }),
                      ),
                      const SizedBox(height: 16),
                      SwitchListTile(
                        value: _remember,
                        onChanged: busy || typing != null ? null : (v) => setState(() => _remember = v),
                        title: const Text('Remember this for next time'),
                        subtitle: const Text('The same sentence will use your fix.'),
                        contentPadding: EdgeInsets.zero,
                      ),
                      const SizedBox(height: 8),
                      FilledButton(
                        onPressed:
                            !busy && typing == null && _changed && _meaning.trim().isNotEmpty ? _save : null,
                        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                        child: const Text('Save'),
                      ),
                      const SizedBox(height: 24),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  bool get _changed => _said.trim() != _originalSaid || _meaning.trim() != _originalMeaning;

  Widget _hearButton({required bool off}) => OutlinedButton(
        onPressed: off ? null : () => widget.controller.hearClip(widget.utterance),
        style: OutlinedButton.styleFrom(
          minimumSize: const Size.fromHeight(48),
          foregroundColor: AppColors.accent,
          side: const BorderSide(color: AppColors.accent),
        ),
        child: const Text('Hear it'),
      );

  /// One card: the text (or the typing field), the two big buttons and a message.
  Widget _card({
    required String title,
    required String text,
    required bool typing,
    required bool busy,
    required bool saying,
    required bool disabled,
    required VoidCallback onSayAgain,
    required VoidCallback onType,
    Widget? hear,
    String? message,
  }) {
    return Container(
      decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(14)),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title,
              style: const TextStyle(
                  color: AppColors.secondaryText, fontSize: 13, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          if (typing) ...[
            TextField(
              controller: _edit,
              autofocus: true,
              style: const TextStyle(color: AppColors.text, fontSize: 18),
              onSubmitted: (_) => _doneTyping(),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: FilledButton(
                    onPressed: busy ? null : _doneTyping,
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                    child: const Text('Done'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton(
                    onPressed: busy ? null : _cancelTyping,
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                      foregroundColor: AppColors.accent,
                      side: const BorderSide(color: AppColors.accent),
                    ),
                    child: const Text('Cancel'),
                  ),
                ),
              ],
            ),
          ] else ...[
            Text(
              text.isEmpty ? 'Nothing clear was heard' : text,
              style: TextStyle(
                color: text.isEmpty ? AppColors.tertiaryText : AppColors.text,
                fontSize: 18,
                height: 1.35,
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: FilledButton(
                    onPressed: busy
                        ? (saying && widget.controller.isSayingAgain
                            ? widget.controller.stopSayingAgain
                            : null)
                        : (disabled ? null : onSayAgain),
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                    child: Text(_sayAgainLabel(saying: saying && busy)),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton(
                    onPressed: busy || disabled ? null : onType,
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                      foregroundColor: AppColors.accent,
                      side: const BorderSide(color: AppColors.accent),
                    ),
                    child: const Text('Type'),
                  ),
                ),
              ],
            ),
            if (hear != null) ...[const SizedBox(height: 8), hear],
          ],
          if (message != null) ...[
            const SizedBox(height: 8),
            Text(message, style: const TextStyle(color: AppColors.warning, fontSize: 14)),
          ],
        ],
      ),
    );
  }

  /// The "Say it again" button label while a listening round runs on this box.
  String _sayAgainLabel({required bool saying}) {
    if (!saying) return 'Say it again';
    return widget.controller.isSayingAgain ? 'Listening… tap when done' : 'Working…';
  }
}