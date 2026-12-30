import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../ai/ondevice/model_store.dart';
import '../app/language_files_channel.dart';
import 'theme.dart';

/// Lets the person add the language files to the device. On first start it is
/// the only screen until the models are there. When [builtIn] is true the app
/// carries the files itself: it unpacks them by itself and restarts on success.
class LanguageFilesScreen extends StatefulWidget {
  const LanguageFilesScreen({super.key, required this.store, this.builtIn = false});

  final OnDeviceModelStore store;

  /// True when the language files are built into the APK and unpack by themselves.
  final bool builtIn;

  @override
  State<LanguageFilesScreen> createState() => _LanguageFilesScreenState();
}

const _firstStartText =
    'Khmer Translator works without internet, so it needs its language files on '
    'this device. Download them from the project page, then tap the button and '
    'choose the file you downloaded.';

const _builtInText =
    'Setting up the language files. This happens once and takes a few minutes. '
    'Keep the app open.';

class _LanguageFilesScreenState extends State<LanguageFilesScreen> {
  final LanguageFilesChannel _channel = LanguageFilesChannel();
  StreamSubscription<({int done, int total})>? _progressSub;
  bool _busy = false;
  ({int done, int total})? _progress;
  String? _error;
  bool _added = false;

  @override
  void initState() {
    super.initState();
    if (widget.builtIn) {
      _busy = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _startBuiltIn());
    }
  }

  @override
  void dispose() {
    _progressSub?.cancel();
    super.dispose();
  }

  Future<void> _choose() async {
    setState(() {
      _busy = true;
      _progress = null;
    });
    _progressSub = _channel.progress().listen((p) {
      if (mounted) setState(() => _progress = p);
    });
    try {
      final names = await _channel.pick();
      if (!mounted) return;
      if (names == null) {
        // Cancelled: nothing changes.
        setState(() => _busy = false);
        return;
      }
      setState(() {
        _busy = false;
        _added = true;
        _error = null;
      });
    } on PlatformException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.message ?? 'Something went wrong.';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Something went wrong.';
        });
      }
    } finally {
      await _progressSub?.cancel();
      _progressSub = null;
    }
  }

  /// Unpacks the built-in files once; restarts the app on success.
  Future<void> _startBuiltIn() async {
    setState(() {
      _busy = true;
      _progress = null;
    });
    _progressSub = _channel.progress().listen((p) {
      if (mounted) setState(() => _progress = p);
    });
    try {
      await _channel.unpackBuiltIn();
      if (!mounted) return;
      setState(() {
        _busy = false;
        _added = true;
        _error = null;
      });
      await _channel.restart();
    } on PlatformException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.message ?? 'Something went wrong.';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Something went wrong.';
        });
      }
    } finally {
      await _progressSub?.cancel();
      _progressSub = null;
    }
  }

  Future<void> _restart() async {
    await _channel.restart();
  }

  @override
  Widget build(BuildContext context) {
    final ready = widget.store.missingFiles().isEmpty;
    final progress = _progress;
    final percent = progress == null || progress.total <= 0
        ? 0
        : (progress.done * 100 / progress.total).round().clamp(0, 100);
    return PopScope(
      // Back is blocked while unpacking.
      canPop: !_busy,
      child: Scaffold(
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  widget.builtIn ? 'Getting ready' : 'Add the language files',
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                        color: AppColors.text,
                        fontWeight: FontWeight.w600,
                      ),
                ),
                const SizedBox(height: 12),
                Text(
                  widget.builtIn ? _builtInText : _firstStartText,
                  style: const TextStyle(
                    color: AppColors.secondaryText,
                    fontSize: 15,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 24),
                if (widget.builtIn) ...[
                  if (_busy) ...[
                    LinearProgressIndicator(
                      value: progress == null || progress.total <= 0
                          ? null
                          : percent / 100,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '$percent% — Keep the app open.',
                      style: const TextStyle(color: AppColors.text, fontSize: 15),
                    ),
                  ] else if (_error != null) ...[
                    Text(
                      _error!,
                      style: const TextStyle(color: AppColors.listening, fontSize: 15),
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: () {
                        setState(() => _error = null);
                        _startBuiltIn();
                      },
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 18),
                        textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                      ),
                      child: const Text('Try again'),
                    ),
                  ],
                ] else if (_busy) ...[
                  LinearProgressIndicator(
                    value: progress == null || progress.total <= 0
                        ? null
                        : percent / 100,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '$percent% — Keep the app open.',
                    style: const TextStyle(color: AppColors.text, fontSize: 15),
                  ),
                ] else if (_error != null) ...[
                  Text(
                    _error!,
                    style: const TextStyle(color: AppColors.listening, fontSize: 15),
                  ),
                  const SizedBox(height: 16),
                  _ChooseButton(onPressed: _choose),
                ] else if (_added && ready) ...[
                  const Text(
                    'Ready. You can delete the downloaded files now.',
                    style: TextStyle(color: AppColors.text, fontSize: 15),
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: _restart,
                    child: const Text('Start'),
                  ),
                ] else if (_added) ...[
                  const Text(
                    'Added. Another file is still needed:',
                    style: TextStyle(color: AppColors.text, fontSize: 15),
                  ),
                  const SizedBox(height: 16),
                  _ChooseButton(onPressed: _choose),
                ] else ...[
                  _ChooseButton(onPressed: _choose),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The big "Choose file" button.
class _ChooseButton extends StatelessWidget {
  const _ChooseButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return FilledButton(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(vertical: 18),
        textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
      ),
      child: const Text('Choose file'),
    );
  }
}