import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/ondevice/model_store.dart';
import 'package:khmer_translator/ui/language_files_screen.dart';
import 'package:khmer_translator/ui/theme.dart';
import 'package:material_ui/material_ui.dart';

const _methods = MethodChannel('khmer_translator/language_files');
const _events = EventChannel('khmer_translator/language_files_events');

/// The six files a ready store needs (see OnDeviceModelStore._allRel).
const _allFiles = [
  'sota/encoder.int8.onnx',
  'sota/tokens.json',
  'nllb/encoder_model_quantized.onnx',
  'nllb/decoder_kv.onnx',
  'nllb/tokenizer.json',
  'speaker/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx',
];

void main() {
  late Directory temp;
  late OnDeviceModelStore store;
  final calls = <String>[];

  setUp(() {
    temp = Directory.systemTemp.createTempSync('language_files_test');
    store = OnDeviceModelStore(temp);
    calls.clear();
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  /// Writes every required file so [store] reports ready.
  void fillStore() {
    for (final rel in _allFiles) {
      final f = File('${temp.path}/$rel');
      f.parent.createSync(recursive: true);
      f.writeAsBytesSync([1, 2, 3]);
    }
  }

  /// Answers method calls on the language files channel and records them.
  void mockMethods(Future<Object?> Function(String method) handler) {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_methods, (call) async {
      calls.add(call.method);
      return handler(call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_methods, null));
  }

  /// Sends one progress event {done: 1, total: 2} as soon as the screen listens.
  void mockOneProgress() {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockStreamHandler(
      _events,
      MockStreamHandler.inline(
        onListen: (arguments, sink) => sink.success({'done': 1, 'total': 2}),
      ),
    );
    addTearDown(() => messenger.setMockStreamHandler(_events, null));
  }

  Future<void> pumpScreen(WidgetTester tester, {bool builtIn = false}) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildAppTheme(),
      themeMode: ThemeMode.dark,
      home: LanguageFilesScreen(store: store, builtIn: builtIn),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('first start explains where the files come from', (tester) async {
    mockMethods((method) async => null);
    await pumpScreen(tester);
    expect(find.text('Add the language files'), findsOneWidget);
    expect(
      find.textContaining('works without internet'),
      findsOneWidget,
    );
    expect(find.text('Choose file'), findsOneWidget);
  });

  testWidgets('shows progress while unpacking', (tester) async {
    final completer = Completer<Object?>();
    mockMethods((method) => completer.future);
    mockOneProgress();
    await pumpScreen(tester);
    await tester.tap(find.text('Choose file'));
    await tester.pump();

    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('50% — Keep the app open.'), findsOneWidget);

    completer.complete(['files.zip']);
    await tester.pumpAndSettle();
    expect(find.text('Added. Another file is still needed:'), findsOneWidget);
  });

  testWidgets('shows each error message in place', (tester) async {
    const errors = {
      'not_language_files': 'That file is not a language file.',
      'space': 'Needs 1.5 GB of free space.',
      'damaged': 'The file is damaged.',
      'failed': 'Something went wrong.',
    };
    for (final entry in errors.entries) {
      mockMethods((method) async => throw PlatformException(
            code: entry.key,
            message: entry.value,
          ));
      await pumpScreen(tester);
      await tester.tap(find.text('Choose file'));
      await tester.pumpAndSettle();
      expect(find.text(entry.value), findsOneWidget, reason: entry.key);
      expect(find.text('Choose file'), findsOneWidget, reason: entry.key);
    }
  });

  testWidgets('success with a ready store offers Start and restarts', (tester) async {
    fillStore();
    mockMethods((method) async => ['files.zip']);
    await pumpScreen(tester);
    await tester.tap(find.text('Choose file'));
    await tester.pumpAndSettle();

    expect(find.text('Ready. You can delete the downloaded files now.'), findsOneWidget);
    expect(find.text('Start'), findsOneWidget);
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(calls, ['pick', 'restart']);
  });

  testWidgets('success with files still missing keeps the choose button', (tester) async {
    mockMethods((method) async => ['files.zip']);
    await pumpScreen(tester);
    await tester.tap(find.text('Choose file'));
    await tester.pumpAndSettle();

    expect(find.text('Added. Another file is still needed:'), findsOneWidget);
    expect(find.text('Choose file'), findsOneWidget);
    expect(find.text('Start'), findsNothing);
  });

  testWidgets('a cancelled pick changes nothing', (tester) async {
    mockMethods((method) async => null);
    await pumpScreen(tester);
    await tester.tap(find.text('Choose file'));
    await tester.pumpAndSettle();

    expect(find.text('Choose file'), findsOneWidget);
    expect(find.text('Ready. You can delete the downloaded files now.'), findsNothing);
    expect(find.text('Added. Another file is still needed:'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('built-in mode unpacks by itself and shows progress', (tester) async {
    final completer = Completer<Object?>();
    mockMethods((method) => completer.future);
    mockOneProgress();
    await pumpScreen(tester, builtIn: true);

    expect(calls, ['unpackBuiltIn']);
    expect(find.text('Getting ready'), findsOneWidget);
    expect(
      find.textContaining('This happens once and takes a few minutes'),
      findsOneWidget,
    );
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('50% — Keep the app open.'), findsOneWidget);

    completer.complete(null);
    await tester.pumpAndSettle();
    expect(calls, ['unpackBuiltIn', 'restart']);
  });

  testWidgets('built-in mode restarts on success', (tester) async {
    mockMethods((method) async => null);
    await pumpScreen(tester, builtIn: true);
    expect(calls, ['unpackBuiltIn', 'restart']);
  });

  testWidgets('built-in mode shows the error and Try again', (tester) async {
    var fail = true;
    mockMethods((method) async {
      if (method == 'unpackBuiltIn' && fail) {
        throw PlatformException(code: 'damaged', message: 'The file is damaged.');
      }
      return null;
    });
    await pumpScreen(tester, builtIn: true);

    expect(find.text('The file is damaged.'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);

    fail = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();

    // The old error is gone and the unpack ran again, then restarted.
    expect(find.text('The file is damaged.'), findsNothing);
    expect(calls, ['unpackBuiltIn', 'unpackBuiltIn', 'restart']);
  });

  testWidgets('fits 360x640 at text scale 2 without overflow', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    mockMethods((method) async => null);
    await pumpScreen(tester);
    expect(tester.takeException(), isNull);
    // The choose button is reachable by scrolling.
    await tester.scrollUntilVisible(find.text('Choose file'), 100);
    expect(tester.takeException(), isNull);
  });
}