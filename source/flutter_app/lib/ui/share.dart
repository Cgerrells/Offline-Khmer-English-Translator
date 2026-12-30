import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import 'theme.dart';

/// Opens the system share sheet with the transcript. On desktop (where sharing
/// falls back to e-mail) copies it to the clipboard instead.
Future<void> shareTranscript(BuildContext context, String text) async {
  if (text.isEmpty) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (isDesktopPlatform) {
    await copyTranscript(context, text);
    return;
  }
  final box = context.findRenderObject() as RenderBox?;
  final origin = box != null && box.hasSize ? box.localToGlobal(Offset.zero) & box.size : null;
  try {
    await SharePlus.instance.share(
      ShareParams(text: text, subject: 'Khmer Translator transcript', sharePositionOrigin: origin),
    );
  } catch (e) {
    await Clipboard.setData(ClipboardData(text: text));
    messenger?.showSnackBar(const SnackBar(content: Text("Couldn't open sharing — transcript copied instead.")));
  }
}

Future<void> copyTranscript(BuildContext context, String text) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  await Clipboard.setData(ClipboardData(text: text));
  messenger?.showSnackBar(const SnackBar(content: Text('Transcript copied'), duration: Duration(seconds: 2)));
}
