import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/translation_types.dart';
import 'package:khmer_translator/audio/audio_chunk.dart';
import 'package:khmer_translator/main.dart';
import 'package:khmer_translator/ui/temple_stage.dart';
import 'package:khmer_translator/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

/// With --dart-define=SHOTS=folder the screens are also saved there as pictures.
const _shots = String.fromEnvironment('SHOTS');

const _sizes = {
  'landscape': Size(1333, 800),
  'portrait': Size(800, 1333),
  'phone': Size(360, 740),
};

final _conversation = [
  TranslatedSegment(
    speaker: 'NEW1',
    start: 0,
    end: 2,
    khmer: 'ថ្ងៃនេះម៉ាក់ធ្វើសម្លម្ជូរ តើកូនឃ្លានហើយឬនៅ?',
    english: 'I made sour soup today. Are you hungry yet?',
  ),
  TranslatedSegment(
    speaker: 'NEW2',
    start: 2,
    end: 4,
    khmer: 'ក្រអូបណាស់។ តើខ្ញុំអាចជួយបានទេ?',
    english: 'It smells amazing. Can I help?',
    fromEnglish: true,
  ),
  TranslatedSegment(
    speaker: 'NEW3',
    start: 4,
    end: 6,
    khmer: 'មកអង្គុយចុះ ម្ហូបរួចរាល់ហើយ។',
    english: 'Come sit down, the food is ready.',
  ),
];

Future<void> _loadFonts() async {
  Future<void> load(String family, List<String> files) {
    final loader = FontLoader(family);
    for (final f in files) {
      loader.addFont(Future.value(ByteData.sublistView(File(f).readAsBytesSync())));
    }
    return loader.load();
  }

  const dir = 'assets/fonts';
  await load('Outfit', ['$dir/Outfit-Regular.ttf', '$dir/Outfit-Medium.ttf', '$dir/Outfit-SemiBold.ttf']);
  await load('Kantumruy Pro', ['$dir/KantumruyPro-Regular.ttf', '$dir/KantumruyPro-SemiBold.ttf']);
  await load('Bodoni Moda', ['$dir/BodoniModa-Regular.ttf']);
  await load('Moul', ['$dir/Moul-Regular.ttf']);
  await load('MaterialIcons', [
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
  ]);
}

void main() {
  setUpAll(_loadFonts);

  Future<Harness> pumpHome(WidgetTester tester, Size size, List<TranslatedSegment> lines) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final h = Harness(translation: lines);
    h.narrator.canSpeakKhmer = true;
    await h.controller.init();
    await tester.pumpWidget(RepaintBoundary(
      key: const ValueKey('shot'),
      child: KhmerTranslatorApp(controller: h.controller),
    ));
    await tester.pump();
    if (lines.isNotEmpty) {
      await h.controller.start();
      h.capture.chunkController
          .add(AudioChunk(samples: Int16List(16000 * 6), startedAt: DateTime(2026, 1, 1, 18, 12)));
    }
    await tester.pumpAndSettle();
    return h;
  }

  Future<void> shoot(WidgetTester tester, String name) async {
    if (_shots.isEmpty) return;
    final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const ValueKey('shot')));
    await tester.runAsync(() async {
      final image = await boundary.toImage();
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$_shots/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  void expectOnScreen(WidgetTester tester, Finder finder, Size size) {
    final rect = tester.getRect(finder);
    expect((Offset.zero & size).contains(rect.topLeft), isTrue, reason: '$rect');
    expect((Offset.zero & size).contains(rect.bottomRight), isTrue, reason: '$rect');
  }

  for (final MapEntry(key: name, value: size) in _sizes.entries) {
    testWidgets('$name: empty screen', (tester) async {
      final h = await pumpHome(tester, size, const []);
      expect(find.text('Tap the button and start talking.'), findsOneWidget);
      expectOnScreen(tester, find.byType(ListenButton), size);
      expectOnScreen(tester, find.text(h.controller.statusText), size);
      await shoot(tester, '$name-empty');
    });

    testWidgets('$name: conversation', (tester) async {
      final h = await pumpHome(tester, size, _conversation);
      // The reversed list builds newest first.
      final cards = tester.widgetList<UtteranceCard>(find.byType(UtteranceCard)).toList();
      expect(cards.map((c) => c.newest), [true, false, false]);
      expectOnScreen(tester, find.byType(ListenButton), size);
      expectOnScreen(tester, find.text(h.controller.statusText), size);

      // The newest line can be read, above the temple.
      final newest = tester.getRect(find.text('Come sit down, the food is ready.'));
      final stage = tester.getRect(find.byType(TempleStage));
      expect(newest.bottom, lessThanOrEqualTo(stage.top + 1));
      expect(newest.top, greaterThan(0));
      expect(stage.top, greaterThan(160)); // room left for the transcript
      await shoot(tester, '$name-ask');

      for (final id in h.controller.recognizer.awaiting.toList()) {
        h.controller.dismissSpeaker(id);
      }
      h.capture.chunkController.add(AudioChunk(samples: Int16List(1600), startedAt: DateTime(2026)));
      await tester.pumpAndSettle();
      await shoot(tester, '$name-talk');
      await h.controller.stop();
    });
  }
}
