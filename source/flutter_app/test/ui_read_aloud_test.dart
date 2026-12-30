import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Size, Switch;
import 'package:khmer_translator/ai/translation_types.dart';
import 'package:khmer_translator/audio/audio_chunk.dart';
import 'package:khmer_translator/audio/output_route.dart';
import 'package:khmer_translator/main.dart';

import 'fakes.dart';

AudioChunk _chunk() => AudioChunk(samples: Int16List(16000 * 2), startedAt: DateTime(2026, 1, 1, 10, 30));

void main() {
  /// Pumps the app with one translated card and returns the harness.
  Future<Harness> pumpHome(
    WidgetTester tester, {
    List<TranslatedSegment>? translation,
    bool khmerVoice = false,
    Size size = const Size(400, 800),
    double textScale = 1.0,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final h = Harness(
      translation: translation ??
          [TranslatedSegment(speaker: 'NEW1', start: 0, end: 2, khmer: 'សួស្តី', english: 'Hello there')],
    );
    h.narrator.canSpeakKhmer = khmerVoice;
    h.narrator.holdLines = true; // lines stay "being spoken" until finishAll
    await h.controller.init();
    await tester.pumpWidget(KhmerTranslatorApp(controller: h.controller));
    await tester.pump();
    await h.controller.start();
    h.capture.chunkController.add(_chunk());
    await tester.pumpAndSettle();
    return h;
  }

  testWidgets('play button shows when the card can be read aloud', (tester) async {
    final h = await pumpHome(tester, khmerVoice: true);
    expect(find.byTooltip('Play translation'), findsOneWidget);

    // A fromEnglish card needs the Khmer voice to be playable.
    h.controller.settings.speakOnSpeaker = true;
    h.translation.result = [
      TranslatedSegment(speaker: 'NEW1', start: 2, end: 4, khmer: 'សួស្តី', english: 'Hello there', fromEnglish: true),
    ];
    h.capture.chunkController.add(_chunk());
    await tester.pumpAndSettle();
    expect(find.byTooltip('Play translation'), findsNWidgets(2));

    // Without the Khmer voice, the Khmer translation cannot be played.
    h.narrator.canSpeakKhmer = false;
    h.controller.stopSpeaking();
    await tester.pumpAndSettle();
    expect(find.byTooltip('Play translation'), findsOneWidget);
    await h.controller.stop();
  });

  testWidgets('no play button for the untranslated placeholder', (tester) async {
    final h = await pumpHome(tester, translation: [
      TranslatedSegment(speaker: 'NEW1', start: 0, end: 2, khmer: '', english: 'Hello there', fromEnglish: true),
    ]);
    expect(find.byTooltip('Play translation'), findsNothing);
    await h.controller.stop();
  });

  testWidgets('press starts the translation, press again stops it', (tester) async {
    final h = await pumpHome(tester);
    final u = h.controller.utterances.single;

    expect(h.controller.playingUtteranceId, isNull);
    await tester.tap(find.byTooltip('Play translation'));
    await tester.pumpAndSettle();

    expect(h.controller.playingUtteranceId, u.id);
    expect(h.narrator.spoken, ['Hello there']);
    expect(h.narrator.lines.single.onTabletSpeaker, isTrue);
    expect(find.byTooltip('Stop'), findsOneWidget);
    expect(find.byTooltip('Play translation'), findsNothing);

    await tester.tap(find.byTooltip('Stop'));
    await tester.pumpAndSettle();

    expect(h.controller.playingUtteranceId, isNull);
    expect(find.byTooltip('Play translation'), findsOneWidget);
    expect(find.byTooltip('Stop'), findsNothing);
    await h.controller.stop();
  });

  testWidgets('the top bar switch reads aloud on the tablet speaker', (tester) async {
    final h = await pumpHome(tester);
    expect(h.controller.settings.speakOnSpeaker, isFalse);

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(h.controller.settings.speakOnSpeaker, isTrue);

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(h.controller.settings.speakOnSpeaker, isFalse);
    await h.controller.stop();
  });

  testWidgets('with headphones the header switch controls khmerWithHeadphones', (tester) async {
    final h = await pumpHome(tester, size: const Size(600, 800));
    h.routes.route = const OutputRoute(RouteKind.headphones, 'Earbuds');
    h.routes.controller.add(h.routes.route);
    await tester.pumpAndSettle();

    expect(find.text('Khmer aloud'), findsOneWidget);
    expect(find.byTooltip('Speak Khmer translations on the speaker'), findsOneWidget);
    expect(h.controller.settings.khmerWithHeadphones, isTrue);
    expect(h.controller.settings.speakOnSpeaker, isFalse);

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(h.controller.settings.khmerWithHeadphones, isFalse);
    expect(h.controller.settings.speakOnSpeaker, isFalse); // left alone

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(h.controller.settings.khmerWithHeadphones, isTrue);
    await h.controller.stop();
  });

  testWidgets('without headphones the header switch reads aloud as before', (tester) async {
    final h = await pumpHome(tester, size: const Size(600, 800));
    expect(find.text('Read aloud'), findsOneWidget);
    expect(find.byTooltip('Read every translation aloud on the speaker'), findsOneWidget);
    expect(h.controller.settings.speakOnSpeaker, isFalse);

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(h.controller.settings.speakOnSpeaker, isTrue);
    expect(h.controller.settings.khmerWithHeadphones, isTrue); // left alone
    await h.controller.stop();
  });

  testWidgets('no overflow at 360 wide with text scale 1.3', (tester) async {
    final h = await pumpHome(
      tester,
      size: const Size(360, 740),
      textScale: 1.3,
      translation: [
        TranslatedSegment(speaker: 'NEW1', start: 0, end: 2, khmer: 'សួស្តី', english: 'Good morning, how much is this fish today?'),
        TranslatedSegment(speaker: 'NEW2', start: 2, end: 4, khmer: 'ម្ភៃពាន់រៀល', english: 'Twenty thousand riel.'),
      ],
    );
    expect(find.text('Twenty thousand riel.'), findsOneWidget);
    // The label is hidden below 480 wide, but the switch and its tooltip stay.
    expect(find.text('Read aloud'), findsNothing);
    expect(find.byTooltip('Read every translation aloud on the speaker'), findsOneWidget);
    await h.controller.stop();
  });
}