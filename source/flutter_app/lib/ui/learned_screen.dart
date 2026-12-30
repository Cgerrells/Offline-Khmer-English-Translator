import 'package:material_ui/material_ui.dart';

import '../storage/correction_store.dart';
import 'theme.dart';

/// Shows, changes and deletes the sentences the user corrected. Newest first.
class LearnedScreen extends StatefulWidget {
  const LearnedScreen({super.key, required this.store});

  final CorrectionStore store;

  static Future<void> open(BuildContext context, CorrectionStore store) {
    return Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => LearnedScreen(store: store)),
    );
  }

  @override
  State<LearnedScreen> createState() => _LearnedScreenState();
}

/// True when [text] holds at least one Khmer letter (U+1780 to U+17FF).
bool _hasKhmerLetter(String text) => RegExp('[\u1780-\u17FF]').hasMatch(text);

/// "Not used yet", "Used once" or "Used 3 times".
String _usageText(int timesUsed) => switch (timesUsed) {
      0 => 'Not used yet',
      1 => 'Used once',
      _ => 'Used $timesUsed times',
    };

class _LearnedScreenState extends State<LearnedScreen> {
  Future<void> _forgetAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.card,
        title: const Text('Forget all?'),
        content: const Text("Forget everything I've learned? This can't be undone."),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: AppColors.listening),
            child: const Text('Forget all'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    // An Undo still on screen must not bring one back.
    ScaffoldMessenger.of(context).removeCurrentSnackBar();
    await widget.store.forgetAll();
  }

  Future<void> _editMeaning(Correction fix) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _MeaningDialog(fix: fix, store: widget.store),
    );
  }

  /// Takes the fix out, then offers to put it back.
  void _delete(Correction fix) {
    widget.store.delete(fix.id);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: const Text('Deleted'),
        persist: false,
        duration: const Duration(seconds: 6),
        action: SnackBarAction(label: 'Undo', onPressed: () => widget.store.restore(fix)),
      ));
  }

  @override
  Widget build(BuildContext context) {
    // Rebuilds whenever the store changes.
    return ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) {
        final fixes = widget.store.all;
        return Scaffold(
          appBar: AppBar(
            title: const Text("What I've learned"),
            actions: [
              TextButton(
                onPressed: fixes.isEmpty ? null : _forgetAll,
                child: const Text('Forget all'),
              ),
            ],
          ),
          body: fixes.isEmpty
              ? const Center(child: Text('Nothing yet. Tap Fix on a line to teach me.'))
              // Lazy: only the visible rows are built, so 2,000 fixes scroll well.
              : ListView.builder(
                  itemCount: fixes.length + 1,
                  itemBuilder: (context, i) {
                    if (i == 0) {
                      return const Padding(
                        padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
                        child: Text(
                          "These stay on this device. A line's kept sound is deleted with its fix.",
                          style: TextStyle(color: AppColors.secondaryText),
                        ),
                      );
                    }
                    final fix = fixes[i - 1];
                    return ListTile(
                      onTap: () => _editMeaning(fix),
                      title: Text(fix.said),
                      subtitle: Text('${fix.meaning}\n${_usageText(fix.timesUsed)}'),
                      trailing: IconButton(
                        tooltip: 'Delete',
                        icon: const Icon(Icons.delete_outline_rounded),
                        color: AppColors.listening,
                        onPressed: () => _delete(fix),
                      ),
                    );
                  },
                ),
        );
      },
    );
  }
}

/// Asks for a new meaning. Blank is refused; the language must match the fix.
class _MeaningDialog extends StatefulWidget {
  const _MeaningDialog({required this.fix, required this.store});

  final Correction fix;
  final CorrectionStore store;

  @override
  State<_MeaningDialog> createState() => _MeaningDialogState();
}

class _MeaningDialogState extends State<_MeaningDialog> {
  late final TextEditingController _edit = TextEditingController(text: widget.fix.meaning);
  String? _error;

  @override
  void dispose() {
    _edit.dispose();
    super.dispose();
  }

  void _save() {
    final text = _edit.text.trim();
    if (text.isEmpty) {
      setState(() => _error = 'Please type a meaning.');
      return;
    }
    final hasKhmer = _hasKhmerLetter(text);
    if (widget.fix.fromEnglish && !hasKhmer) {
      setState(() => _error = 'Please type it in Khmer.');
      return;
    }
    if (!widget.fix.fromEnglish && hasKhmer) {
      setState(() => _error = 'Please type it in English.');
      return;
    }
    widget.store.changeMeaning(widget.fix.id, text);
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppColors.card,
      title: Text(widget.fix.said),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _edit,
            autofocus: true,
            decoration: InputDecoration(errorText: _error),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        TextButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
