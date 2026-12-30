import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'ai/ondevice/engine_loader.dart';
import 'ai/ondevice/model_store.dart';
import 'ai/ondevice/on_device_service.dart';
import 'app/heat_guard.dart';
import 'app/language_files_channel.dart';
import 'app/translator_controller.dart';
import 'storage/conversation_store.dart';
import 'storage/correction_store.dart';
import 'storage/family_store.dart';
import 'storage/recording_store.dart';
import 'storage/settings.dart';
import 'tts/narrator.dart';
import 'tts/offline_speech_engine.dart';
import 'ui/home_screen.dart';
import 'ui/language_files_screen.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!isDesktopPlatform) {
    // Phones: portrait (tablets/desktop windows may rotate / resize freely).
    final view = WidgetsBinding.instance.platformDispatcher.views.firstOrNull;
    final shortestSide = view == null ? 0.0 : (view.physicalSize / view.devicePixelRatio).shortestSide;
    if (shortestSide < 600) {
      await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    }
  }
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Color(0x00000000),
    statusBarIconBrightness: Brightness.light,
    statusBarBrightness: Brightness.dark,
    systemNavigationBarColor: AppColors.background,
    systemNavigationBarIconBrightness: Brightness.light,
  ));

  if (Platform.isAndroid) {
    final store = await OnDeviceModelStore.forApp();
    // The APK may carry the language files itself: unpack them before anything else.
    if (await _builtInNeeded()) {
      runApp(_app(LanguageFilesScreen(store: store, builtIn: true)));
      return;
    }
    // No models on the device yet: only the language files screen.
    if (!store.isReady) {
      runApp(_app(LanguageFilesScreen(store: store)));
      return;
    }
  }

  final settings = await AppSettings.load();
  final family = await FamilyStore.load();
  final corrections = await CorrectionStore.open();
  final heat = HeatGuard();
  final translationService =
      OnDeviceTranslationService(() => loadOnDeviceEngine(hurry: () => heat.isHot.value),
          fixFor: corrections?.meaningOf);
  final conversation = await ConversationStore.open();
  final saved = await conversation?.read();
  final recordings = await RecordingStore.open();
  final controller = TranslatorController(
    settings: settings,
    family: family,
    narrator: Narrator(engine: OfflineSpeechEngine()),
    translationFactory: () => translationService,
    conversation: conversation,
    saved: saved,
    recordings: recordings,
    corrections: corrections,
    clipPlayer: Platform.isAndroid ? ChannelSpeechPlayer() : null,
    heat: Platform.isAndroid ? heat : null,
  );
  runApp(KhmerTranslatorApp(controller: controller));
  await controller.init();
  unawaited(translationService.warmUp());
}

class KhmerTranslatorApp extends StatelessWidget {
  const KhmerTranslatorApp({super.key, required this.controller});

  final TranslatorController controller;

  @override
  Widget build(BuildContext context) {
    return _app(HomeScreen(controller: controller));
  }
}

/// The one app shell every screen runs in.
Widget _app(Widget home) => MaterialApp(
      title: 'Khmer Translator',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      darkTheme: buildAppTheme(),
      themeMode: ThemeMode.dark,
      home: home,
    );

/// True when the APK carries language files that are not unpacked yet.
/// A missing channel or any error counts as false.
Future<bool> _builtInNeeded() async {
  try {
    return await LanguageFilesChannel().builtInNeeded();
  } catch (_) {
    return false;
  }
}
