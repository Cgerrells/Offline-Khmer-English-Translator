import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/translation_types.dart';
import 'package:khmer_translator/audio/audio_chunk.dart';
import 'package:khmer_translator/main.dart';
import 'package:khmer_translator/storage/correction_store.dart';
import 'package:khmer_translator/ui/face_to_face_view.dart';
import 'package:material_ui/material_ui.dart';

import '../../test/fakes.dart';

// Galaxy S26 Ultra: 1080x2340 physical pixels at 2.8125 => 384x832 logical.
const double dpr = 2.8125;
const Size physical = Size(1080, 2340);
const double padTop = 106;
const double padBottom = 60;

const ValueKey<String> _shotKey = ValueKey<String>('promo-shot');

AudioChunk _chunk() =>
    AudioChunk(samples: Int16List(16000 * 2), startedAt: DateTime(2026, 1, 1, 10, 30));

TranslatedSegment _seg(Map<String, dynamic> j) => TranslatedSegment(
      speaker: j['speaker'] as String,
      start: 0,
      end: 2,
      khmer: j['khmer'] as String,
      english: j['english'] as String,
      fromEnglish: j['fromEnglish'] as bool,
    );

Future<ByteData> _asset(String path) =>
    Future<ByteData>.value(File(path).readAsBytesSync().buffer.asByteData());

Future<void> _loadFonts() async {
  final loaders = <FontLoader>[
    FontLoader('Outfit')
      ..addFont(_asset('assets/fonts/Outfit-Regular.ttf'))
      ..addFont(_asset('assets/fonts/Outfit-Medium.ttf'))
      ..addFont(_asset('assets/fonts/Outfit-SemiBold.ttf')),
    FontLoader('Kantumruy Pro')
      ..addFont(_asset('assets/fonts/KantumruyPro-Regular.ttf'))
      ..addFont(_asset('assets/fonts/KantumruyPro-SemiBold.ttf')),
    FontLoader('Bodoni Moda')..addFont(_asset('assets/fonts/BodoniModa-Regular.ttf')),
    FontLoader('Moul')..addFont(_asset('assets/fonts/Moul-Regular.ttf')),
    FontLoader('Roboto')
      ..addFont(_asset('C:/Users/you/flutter/bin/cache/artifacts/material_fonts/roboto-regular.ttf'))
      ..addFont(_asset('C:/Users/you/flutter/bin/cache/artifacts/material_fonts/roboto-medium.ttf')),
    FontLoader('MaterialIcons')
      ..addFont(_asset(
          'C:/Users/you/flutter/bin/cache/artifacts/material_fonts/materialicons-regular.otf')),
  ];
  for (final loader in loaders) {
    await loader.load();
  }
}

void main() {
  late Map<String, dynamic> data;
  late List<dynamic> lines;
  late Map<String, dynamic> fix;

  setUpAll(() async {
    await _loadFonts();
    data = jsonDecode(File('tool/promo/lines.json').readAsStringSync()) as Map<String, dynamic>;
    lines = data['lines'] as List<dynamic>;
    fix = data['fix'] as Map<String, dynamic>;
  });

  /// Pumps the app at the S26 Ultra size; the shot boundary wraps the whole app.
  Future<Harness> pumpApp(WidgetTester tester, {CorrectionStore? corrections}) async {
    tester.view.physicalSize = physical;
    tester.view.devicePixelRatio = dpr;
    tester.view.padding = FakeViewPadding(top: padTop, bottom: padBottom);
    tester.view.viewPadding = FakeViewPadding(top: padTop, bottom: padBottom);
    addTearDown(tester.view.reset);
    final h = Harness(translation: <TranslatedSegment>[], corrections: corrections);
    h.narrator.canSpeakKhmer = true;
    h.controller.settings.meVoiceTipShown = true; // no one-time tip in the pictures
    await h.controller.init();
    await tester.pumpWidget(
        RepaintBoundary(key: _shotKey, child: KhmerTranslatorApp(controller: h.controller)));
    await tester.pump();
    await h.controller.start();
    await tester.pumpAndSettle();
    return h;
  }

  /// Feeds one clip carrying [seg], then names and dismisses its speaker so no
  /// name question is in the picture.
  Future<void> addLine(WidgetTester tester, Harness h, Map<String, dynamic> j) async {
    h.translation.result = [_seg(j)];
    h.capture.chunkController.add(_chunk());
    await tester.pumpAndSettle();
    final id = h.controller.utterances.last.speakerId;
    await h.controller.renameSpeaker(id, j['name'] as String, remember: false);
    h.controller.dismissSpeaker(id);
    await tester.pumpAndSettle();
  }

  /// Saves the shot boundary as a PNG exactly 1080x2340.
  Future<void> shoot(WidgetTester tester, String name) async {
    final dir = Directory('tool/promo/shots');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(_shotKey));
    final image = await tester.runAsync<ui.Image?>(() => boundary.toImage(pixelRatio: dpr));
    final bytes = await tester.runAsync<ByteData?>(
        () => image!.toByteData(format: ui.ImageByteFormat.png));
    File('tool/promo/shots/$name').writeAsBytesSync(bytes!.buffer.asUint8List());
  }

  /// Prints where to put the tap ring, in picture pixels.
  void where(WidgetTester tester, String what, Finder finder) {
    final c = tester.getCenter(finder) * dpr;
    debugPrint('WHERE $what ${c.dx.round()} ${c.dy.round()}');
  }

  Future<void> openFaceToFace(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Face-to-face view'));
    await tester.pumpAndSettle();
  }

  testWidgets('home_1 and home_2', (tester) async {
    debugDisableShadows = false;
    final h = await pumpApp(tester);
    h.controller.toggleListening();
    await tester.pumpAndSettle();
    where(tester, 'face button', find.byTooltip('Face-to-face view'));
    await shoot(tester, 'home_0.png');
    h.controller.toggleListening();
    await tester.pumpAndSettle();
    await addLine(tester, h, lines[0]);
    await shoot(tester, 'home_1.png');
    await addLine(tester, h, lines[1]);
    h.controller.toggleListening(); // microphone off
    await tester.pumpAndSettle();
    await shoot(tester, 'home_2.png');
    debugDisableShadows = true;
  });

  testWidgets('face_0, face_0_en, face_1, face_1_km, face_2', (tester) async {
    debugDisableShadows = false;
    final h = await pumpApp(tester);
    await openFaceToFace(tester);
    expect(find.byType(FaceToFaceView), findsOneWidget);
    await shoot(tester, 'face_0.png');

    await tester.tap(find.byKey(const ValueKey('talk-english')));
    await tester.pumpAndSettle();
    expect(find.text('Listening'), findsOneWidget);
    await shoot(tester, 'face_0_en.png');

    await tester.tap(find.byKey(const ValueKey('talk-english'))); // nobody talking again
    await tester.pumpAndSettle();
    await addLine(tester, h, lines[0]);
    await shoot(tester, 'face_1.png');

    await tester.tap(find.byKey(const ValueKey('talk-khmer')));
    await tester.pumpAndSettle();
    await shoot(tester, 'face_1_km.png');

    await tester.tap(find.byKey(const ValueKey('talk-khmer')));
    await tester.pumpAndSettle();
    await addLine(tester, h, lines[1]);
    where(tester, 'english', find.byKey(const ValueKey('talk-english')));
    where(tester, 'khmer', find.byKey(const ValueKey('talk-khmer')));
    where(tester, 'x', find.byTooltip('Close face-to-face view'));
    await shoot(tester, 'face_2.png');
    debugDisableShadows = true;
  });

  /// Pumps the app with the two example lines plus the wrong fix line as newest.
  Future<Harness> pumpWithWrongLine(WidgetTester tester,
      {CorrectionStore? corrections}) async {
    final h = await pumpApp(tester, corrections: corrections);
    await addLine(tester, h, lines[0]);
    await addLine(tester, h, lines[1]);
    await addLine(tester, h, {
      'speaker': 'NEW2',
      'name': 'Grandma',
      'khmer': fix['khmer'],
      'english': fix['wrongEnglish'],
      'fromEnglish': false,
    });
    return h;
  }

  testWidgets('fix_line, fix_open, fix_typed, fix_done', (tester) async {
    debugDisableShadows = false;
    await pumpWithWrongLine(tester);
    where(tester, 'fix', find.text('Fix'));
    await shoot(tester, 'fix_line.png');

    await tester.tap(find.text('Fix'));
    await tester.pumpAndSettle();
    await shoot(tester, 'fix_open.png');

    await tester.tap(find.text('Type').at(1)); // the meaning card
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), fix['rightEnglish'] as String);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    where(tester, 'save', find.text('Save'));
    await shoot(tester, 'fix_typed.png');

    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Fixed'), findsOneWidget); // the snack bar is allowed here
    await shoot(tester, 'fix_done.png');
    debugDisableShadows = true;
  });

  testWidgets('learned', (tester) async {
    debugDisableShadows = false;
    final store = CorrectionStore.inMemory();
    await pumpWithWrongLine(tester, corrections: store);
    await tester.tap(find.text('Fix'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Type').at(1));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), fix['rightEnglish'] as String);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text("What I've learned"));
    await tester.pumpAndSettle();
    await tester.tap(find.text("What I've learned"));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 12));
    await tester.pumpAndSettle();
    await shoot(tester, 'learned.png');
    debugDisableShadows = true;
  });

  testWidgets('settings_face', (tester) async {
    debugDisableShadows = false;
    final h = await pumpApp(tester);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    final tile = find.widgetWithText(SwitchListTile, 'Face-to-face view');
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(h.controller.settings.faceToFace, isTrue);
    await shoot(tester, 'settings_face.png');
    debugDisableShadows = true;
  });
}