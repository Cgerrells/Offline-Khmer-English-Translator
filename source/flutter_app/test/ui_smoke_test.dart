import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show AlertDialog, Size, TextField;
import 'package:khmer_translator/app/translator_controller.dart';
import 'package:khmer_translator/ai/translation_types.dart';
import 'package:khmer_translator/app/family_recognizer.dart';
import 'package:khmer_translator/audio/audio_chunk.dart';
import 'package:khmer_translator/audio/output_route.dart';
import 'package:khmer_translator/main.dart';
import 'package:khmer_translator/ui/widgets.dart' show RecognitionPrompt;
import 'package:khmer_translator/storage/family_store.dart';
import 'package:khmer_translator/tts/narrator.dart';

import 'fakes.dart';

AudioChunk _chunk() => AudioChunk(samples: Int16List(16000 * 2), startedAt: DateTime(2026, 1, 1, 10, 30));

void main() {
  testWidgets('a translated clip appears as a card with a speaker chip', (tester) async {
    final h = Harness(
      translation: [TranslatedSegment(speaker: 'NEW1', start: 0, end: 2, khmer: 'សួស្តី', english: 'Hello there')],
    );
    h.controller.settings.speakOnSpeaker = true;
    await h.controller.init();
    await tester.pumpWidget(KhmerTranslatorApp(controller: h.controller));
    await tester.pump();

    await tester.tap(find.bySemanticsLabel('Start listening'));
    await tester.pump();
    expect(h.controller.isListening, isTrue);
    expect(find.text('Listening…'), findsOneWidget);

    h.capture.chunkController.add(_chunk());
    await tester.pumpAndSettle();

    expect(find.text('Hello there'), findsOneWidget);
    expect(find.text('សួស្តី'), findsOneWidget);
    expect(find.text('Speaker 1'), findsOneWidget);
    expect(h.narrator.spoken, ['Speaker 1: Hello there']);
    expect(h.controller.transcriptText, 'Speaker 1: Hello there (សួស្តី)');

    // Tap the chip → rename sheet.
    await tester.tap(find.text('Speaker 1'));
    await tester.pumpAndSettle();
    expect(find.text('Used in the transcript and when announcing who is speaking.'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Speaker 1'), 'Sokha');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Sokha'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('Stop listening'));
    await tester.pump();
  });

  testWidgets('fromEnglish card shows the Khmer translation big and the transcript small',
      (tester) async {
    final h = Harness(
      translation: [
        TranslatedSegment(
          speaker: 'NEW1',
          start: 0,
          end: 2,
          khmer: 'សួស្តី',
          english: 'Hello there',
          fromEnglish: true,
        ),
      ],
    );
    h.controller.settings.speakOnSpeaker = true;
    await h.controller.init();
    await tester.pumpWidget(KhmerTranslatorApp(controller: h.controller));
    await tester.pump();

    await tester.tap(find.bySemanticsLabel('Start listening'));
    await tester.pump();
    h.capture.chunkController.add(_chunk());
    await tester.pumpAndSettle();

    expect(find.text('សួស្តី'), findsOneWidget);
    expect(find.text('Hello there'), findsOneWidget);
    // English speech is already English: never narrated aloud.
    expect(h.narrator.spoken, isEmpty);
    expect(h.controller.utterances.single.fromEnglish, isTrue);

    await tester.tap(find.bySemanticsLabel('Stop listening'));
    await tester.pump();
  });

  testWidgets('fromEnglish card with empty Khmer shows the untranslated text',
      (tester) async {
    final h = Harness(
      translation: [
        TranslatedSegment(
          speaker: 'NEW1',
          start: 0,
          end: 2,
          khmer: '',
          english: 'Hello there',
          fromEnglish: true,
        ),
      ],
    );
    h.controller.settings.speakOnSpeaker = true;
    await h.controller.init();
    await tester.pumpWidget(KhmerTranslatorApp(controller: h.controller));
    await tester.pump();

    await tester.tap(find.bySemanticsLabel('Start listening'));
    await tester.pump();
    h.capture.chunkController.add(_chunk());
    await tester.pumpAndSettle();

    expect(find.text('Hello there'), findsOneWidget);
    expect(find.text(TranslatorController.untranslatedCardText), findsOneWidget);
    expect(h.narrator.spoken, isEmpty);

    await tester.tap(find.bySemanticsLabel('Stop listening'));
    await tester.pump();
  });

  testWidgets('Khmer card hides the translation when showKhmer is false',
      (tester) async {
    final h = Harness(
      translation: [
        TranslatedSegment(speaker: 'NEW1', start: 0, end: 2, khmer: 'សួស្តី', english: 'Hello there'),
      ],
    );
    h.controller.settings.speakOnSpeaker = true;
    h.controller.settings.showKhmer = false;
    await h.controller.init();
    await tester.pumpWidget(KhmerTranslatorApp(controller: h.controller));
    await tester.pump();

    await tester.tap(find.bySemanticsLabel('Start listening'));
    await tester.pump();
    h.capture.chunkController.add(_chunk());
    await tester.pumpAndSettle();

    expect(find.text('Hello there'), findsOneWidget);
    expect(find.text('សួស្តី'), findsNothing);
    expect(h.narrator.spoken, ['Speaker 1: Hello there']);

    await tester.tap(find.bySemanticsLabel('Stop listening'));
    await tester.pump();
  });

  testWidgets('denied microphone shows the platform-specific explanation', (tester) async {
    final h = Harness();
    h.capture.permission = false;
    await h.controller.init();
    await tester.pumpWidget(KhmerTranslatorApp(controller: h.controller));
    await tester.pump();

    await h.controller.start();
    await tester.pumpAndSettle();
    expect(find.textContaining('Permissions › Microphone'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);

    // "Open Settings" asks MainActivity to open the app's settings page.
    const channel = MethodChannel('khmer_translator/audio_route');
    final calls = <String>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.tap(find.text('Open Settings'));
    await tester.pump();
    expect(calls, ['openAppSettings']);
  });

  test('identify runs only when the queue is idle', () async {
    final family = FamilyStore.inMemory();
    await family.add(name: 'Mom', sample: Int16List(16000 * 3), voiceIndex: 2);
    final h = Harness(
      family: family,
      translation: [TranslatedSegment(speaker: 'NEW1', start: 0, end: 2, khmer: 'សួស្តី', english: 'Hello')],
    );
    h.translation.gateTranslations = true;
    await h.controller.init();
    await h.controller.start();

    h.capture.chunkController.add(_chunk());
    h.capture.chunkController.add(_chunk());
    await pumpEventQueue();
    expect(h.translation.pendingTranslations, hasLength(1));

    h.translation.pendingTranslations[0].complete();
    await pumpEventQueue();
    expect(h.controller.utterances, hasLength(1));
    expect(h.translation.pendingTranslations, hasLength(2));
    expect(h.translation.identifyCalls, isEmpty);

    h.translation.pendingTranslations[1].complete();
    await pumpEventQueue();
    expect(h.controller.utterances, hasLength(2));
    expect(h.translation.identifyCalls, isNotEmpty);
    expect(h.translation.identifyCalls.first, ['P1']);
    await h.controller.stop();
  });

  test('confirming a guess names the speaker once in narration', () async {
    final family = FamilyStore.inMemory();
    final mom = await family.add(name: 'Mom', sample: Int16List(16000 * 3), voiceIndex: 2);
    final h = Harness(
      family: family,
      translation: [TranslatedSegment(speaker: 'NEW1', start: 0, end: 2, khmer: '', english: 'Hello')],
    );
    h.controller.settings.speakOnSpeaker = true;
    h.translation.identifyResult = const IdentifyResult('P1', MatchConfidence.medium);
    await h.controller.init();
    await h.controller.start();
    h.capture.chunkController.add(_chunk());
    await pumpEventQueue();

    expect(h.controller.recognizer.stateOf('S1'), RecognitionState.guess);
    expect(h.controller.recognizer.guessOf('S1'), mom.id);
    h.controller.confirmSpeaker('S1');
    expect(h.controller.speaker('S1')!.name, 'Mom');
    expect(h.narrator.spoken.last, 'Speaker 1 is Mom');

    // Renaming a linked speaker renames the saved person too.
    await h.controller.renameSpeaker('S1', 'Mother', remember: false);
    expect(family.person(mom.id)!.name, 'Mother');

    h.controller.clearConversation();
    expect(h.controller.recognizer.awaiting, isEmpty);
    await h.controller.stop();
  });

  test('merging a confirmed speaker into an unconfirmed one confirms the target', () async {
    final family = FamilyStore.inMemory();
    final mom = await family.add(name: 'Mom', sample: Int16List(16000 * 3), voiceIndex: 2);
    final h = Harness(
      family: family,
      translation: [TranslatedSegment(speaker: 'NEW1', start: 0, end: 2, khmer: '', english: 'Hello')],
    );
    h.controller.settings.speakOnSpeaker = true;
    h.translation.identifyResult = const IdentifyResult('P1', MatchConfidence.medium);
    await h.controller.init();
    await h.controller.start();
    h.capture.chunkController.add(_chunk());
    await pumpEventQueue();
    h.controller.confirmSpeaker('S1');
    h.translation.result = [TranslatedSegment(speaker: 'NEW2', start: 0, end: 2, khmer: '', english: 'Hello')];
    h.capture.chunkController.add(_chunk());
    await pumpEventQueue();
    expect(h.controller.recognizer.stateOf('S2'), RecognitionState.guess);
    expect(h.controller.recognizer.awaiting, ['S2']);

    h.controller.merge('S1', 'S2');
    expect(h.controller.speaker('S2')!.personId, mom.id);
    expect(h.controller.recognizer.stateOf('S2'), RecognitionState.confirmed);
    expect(h.controller.recognizer.awaiting, isEmpty);

    // Someone else speaks, so the next line from S2 announces its name.
    h.translation.result = [TranslatedSegment(speaker: 'NEW3', start: 0, end: 2, khmer: '', english: 'Hi')];
    h.capture.chunkController.add(_chunk());
    await pumpEventQueue();
    h.translation.result = [TranslatedSegment(speaker: 'S2', start: 0, end: 2, khmer: '', english: 'Again')];
    h.capture.chunkController.add(_chunk());
    await pumpEventQueue();
    expect(h.narrator.spoken.last, 'Mom: Again');
    await h.controller.stop();
  });


  Future<(Harness, SavedPerson)> pumpWithGuess(WidgetTester tester, {List<TranslatedSegment>? segments}) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final family = FamilyStore.inMemory();
    final mom = await family.add(name: 'Mom', sample: Int16List(16000 * 3), voiceIndex: 2);
    final h = Harness(
      family: family,
      translation: segments ?? [TranslatedSegment(speaker: 'NEW1', start: 0, end: 2, khmer: '', english: 'Hello')],
    );
    h.translation.identifyResult = const IdentifyResult('P1', MatchConfidence.medium);
    await h.controller.init();
    await tester.pumpWidget(KhmerTranslatorApp(controller: h.controller));
    await tester.pump();
    await h.controller.start();
    h.capture.chunkController.add(_chunk());
    await tester.pumpAndSettle();
    return (h, mom);
  }

  testWidgets('guess prompt shows on first card and ✓ renames all lines', (tester) async {
    final (h, _) = await pumpWithGuess(tester);
    h.translation.result = [TranslatedSegment(speaker: 'S1', start: 0, end: 2, khmer: '', english: 'Again')];
    h.capture.chunkController.add(_chunk());
    await tester.pumpAndSettle();
    expect(h.controller.utterances, hasLength(2));
    expect(find.text('Is this Mom?'), findsOneWidget); // only on the first card
    expect(find.text('1 person to confirm ›'), findsOneWidget);

    await tester.tap(find.byTooltip('Yes, this is Mom'));
    await tester.pumpAndSettle();
    expect(find.text('Mom'), findsNWidgets(2));
    expect(find.text('Is this Mom?'), findsNothing);
    expect(find.text('1 person to confirm ›'), findsNothing);
    expect(find.text('Named Mom'), findsOneWidget);
    await h.controller.stop();
  });

  testWidgets('✗ turns into who is this without opening a sheet', (tester) async {
    final (h, _) = await pumpWithGuess(tester);
    await tester.tap(find.byTooltip('No, not Mom'));
    await tester.pumpAndSettle();
    expect(find.text('Who is this? ›'), findsOneWidget);
    expect(find.text('Used in the transcript and when announcing who is speaking.'), findsNothing);

    await tester.tap(find.byTooltip('Not now'));
    await tester.pumpAndSettle();
    expect(find.text('Who is this? ›'), findsNothing);
    expect(h.controller.recognizer.stateOf('S1'), RecognitionState.dismissed);
    await h.controller.stop();
  });

  testWidgets('Who is this? opens the speaker editor', (tester) async {
    final (h, _) = await pumpWithGuess(tester);
    await tester.tap(find.byTooltip('No, not Mom'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Who is this? ›'));
    await tester.pumpAndSettle();
    expect(find.text('Used in the transcript and when announcing who is speaking.'), findsOneWidget);
    await h.controller.stop();
  });

  testWidgets('only one prompt; others get a ? badge; row counts and hides', (tester) async {
    final (h, _) = await pumpWithGuess(tester, segments: [
      TranslatedSegment(speaker: 'NEW1', start: 0, end: 1, khmer: '', english: 'First line'),
      TranslatedSegment(speaker: 'NEW2', start: 1, end: 2, khmer: '', english: 'Second line'),
    ]);
    h.translation.result = [
      TranslatedSegment(speaker: 'NEW1', start: 0, end: 1, khmer: '', english: 'First line'),
      TranslatedSegment(speaker: 'NEW3', start: 1, end: 2, khmer: '', english: 'Second line'),
    ];
    h.capture.chunkController.add(_chunk());
    await tester.pumpAndSettle();
    expect(h.controller.recognizer.awaiting.length, 2);
    expect(find.byType(RecognitionPrompt), findsOneWidget);
    expect(find.byKey(const ValueKey('unconfirmed-badge')), findsOneWidget);
    expect(find.text('2 people to confirm ›'), findsOneWidget);

    await tester.tap(find.text('2 people to confirm ›'));
    await tester.pumpAndSettle();

    h.controller.dismissSpeaker('S1');
    h.controller.dismissSpeaker('S2');
    await tester.pumpAndSettle();
    expect(find.textContaining('to confirm'), findsNothing);
    expect(find.byType(RecognitionPrompt), findsNothing);
    await h.controller.stop();
  });

  testWidgets('undo snackbar unlinks', (tester) async {
    final (h, _) = await pumpWithGuess(tester);
    await tester.tap(find.byTooltip('Yes, this is Mom'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(h.controller.speaker('S1')!.personId, isNotNull);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(h.controller.speaker('S1')!.personId, isNull);
    expect(find.text('Who is this? ›'), findsOneWidget);
    await h.controller.stop();
  });

  testWidgets('no undo for a ✓ that merged into an already-confirmed speaker', (tester) async {
    final (h, mom) = await pumpWithGuess(tester);
    h.controller.confirmSpeaker('S1');
    h.translation.result = [TranslatedSegment(speaker: 'NEW2', start: 0, end: 2, khmer: '', english: 'Hello')];
    h.capture.chunkController.add(_chunk());
    await tester.pumpAndSettle();
    expect(h.controller.recognizer.stateOf('S2'), RecognitionState.guess);

    await tester.tap(find.byTooltip('Yes, this is Mom'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(h.controller.speaker('S2')!.id, 'S1');
    expect(find.text('Undo'), findsNothing);
    // And Undo for the merged-away id is a no-op.
    h.controller.undoSpeaker('S2');
    expect(h.controller.speaker('S1')!.personId, mom.id);
    await h.controller.stop();
  });

  group('speaker sheet', () {
    const tip ='Name this speaker, pick who it is, or merge with another';

    Future<Harness> pumpSheet(WidgetTester tester, {required List<String> names, bool guess = false}) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final family = FamilyStore.inMemory();
      for (final n in names) {
        await family.add(name: n, sample: Int16List(16000 * 3), voiceIndex: 1);
      }
      final h = Harness(
        family: family,
        translation: [TranslatedSegment(speaker: 'NEW1', start: 0, end: 2, khmer: '', english: 'Hello')],
      );
      if (guess) h.translation.identifyResult = IdentifyResult('P${names.length}', MatchConfidence.medium);
      await h.controller.init();
      await tester.pumpWidget(KhmerTranslatorApp(controller: h.controller));
      await tester.pump();
      await h.controller.start();
      h.capture.chunkController.add(_chunk());
      await tester.pumpAndSettle();
      return h;
    }

    Future<void> openSheet(WidgetTester tester) async {
      await tester.tap(find.byTooltip(tip));
      await tester.pumpAndSettle();
    }

    testWidgets('this is list puts guess first and picks', (tester) async {
      final h = await pumpSheet(tester, names: ['Aunt', 'Dad', 'Mom'], guess: true);
      final guessed = h.controller.recognizer.guessOf('S1');
      expect(guessed, isNotNull);
      final guessName = h.controller.family.person(guessed!)!.name;
      await openSheet(tester);
      expect(find.text('THIS IS…'), findsOneWidget);
      final firstRow = find.byKey(const ValueKey('this-is-0'));
      expect(find.descendant(of: firstRow, matching: find.text(guessName)), findsOneWidget);
      await tester.tap(firstRow);
      await tester.pumpAndSettle();
      expect(h.controller.speaker('S1')!.personId, guessed);
      expect(find.text('THIS IS…'), findsNothing);
      await h.controller.stop();
    });

    testWidgets('show all expands', (tester) async {
      final h = await pumpSheet(tester, names: ['A', 'B', 'C', 'D', 'E', 'F', 'G']);
      await openSheet(tester);
      expect(find.byKey(const ValueKey('this-is-4')), findsOneWidget);
      expect(find.byKey(const ValueKey('this-is-5')), findsNothing);
      await tester.ensureVisible(find.text('Show all 7 ›'));
      await tester.tap(find.text('Show all 7 ›'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('this-is-6'), skipOffstage: false), findsOneWidget);
      expect(find.text('Show all 7 ›'), findsNothing);
      await h.controller.stop();
    });

    testWidgets('save with remember creates a saved person', (tester) async {
      final h = await pumpSheet(tester, names: []);
      await openSheet(tester);
      expect(find.text('THIS IS…'), findsNothing);
      expect(find.text('Remember this voice'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Grandma');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(h.controller.family.people.map((p) => p.name), ['Grandma']);
      expect(h.controller.speaker('S1')!.personId, h.controller.family.people.single.id);
      await h.controller.stop();
    });

    testWidgets('save with remember off does not', (tester) async {
      final h = await pumpSheet(tester, names: []);
      await openSheet(tester);
      await tester.tap(find.text('Remember this voice'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'Grandma');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(h.controller.family.people, isEmpty);
      expect(h.controller.speaker('S1')!.name, 'Grandma');
      await h.controller.stop();
    });

    testWidgets('unlink row shows for linked speaker', (tester) async {
      final h = await pumpSheet(tester, names: ['Mom']);
      final mom = h.controller.family.people.single;
      h.controller.pickPerson('S1', mom.id);
      await tester.pumpAndSettle();
      await openSheet(tester);
      expect(find.text('Remember this voice'), findsNothing);
      expect(find.text('THIS IS…'), findsNothing);
      await tester.ensureVisible(find.text('Not Mom — unlink'));
      await tester.tap(find.text('Not Mom — unlink'));
      await tester.pumpAndSettle();
      expect(h.controller.speaker('S1')!.personId, isNull);
      await h.controller.stop();
    });

    testWidgets('sheet without audio hides the remember switch but still renames', (tester) async {
      final h = await pumpSheet(tester, names: []);
      h.controller.speaker('S1')!.referenceSamples = Int16List(0);
      await openSheet(tester);
      expect(find.text('Remember this voice'), findsNothing);
      await tester.enterText(find.byType(TextField), 'Grandma');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(h.controller.family.people, isEmpty);
      expect(h.controller.speaker('S1')!.name, 'Grandma');
      await h.controller.stop();
    });

    testWidgets('sheet fits 320x560 with the full list expanded', (tester) async {
      final h = await pumpSheet(tester, names: ['A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I']);
      tester.view.physicalSize = const Size(320, 560);
      await tester.pumpAndSettle();
      await openSheet(tester);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('Show all 9 ›'));
      await tester.tap(find.text('Show all 9 ›'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('this-is-8'), skipOffstage: false), findsOneWidget);
      expect(tester.takeException(), isNull);
      await h.controller.stop();
    });

    testWidgets('linked speaker sheet with unlink row fits 320x560', (tester) async {
      final h = await pumpSheet(tester, names: ['Mom', 'Dad']);
      h.controller.pickPerson('S1', h.controller.family.people.first.id);
      tester.view.physicalSize = const Size(320, 560);
      await tester.pumpAndSettle();
      await openSheet(tester);
      expect(find.textContaining('— unlink', skipOffstage: false), findsOneWidget);
      expect(tester.takeException(), isNull);
      await h.controller.stop();
    });
  });

  group('settings family', () {
    const footer = 'Names and voice samples never go online. '
        'They stay on this device, and in any backup you copy to your own computer.';

    Future<Harness> pumpSettings(WidgetTester tester, {List<String> names = const []}) async {
      tester.view.physicalSize = const Size(320, 560);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final family = FamilyStore.inMemory();
      for (final n in names) {
        await family.add(name: n, sample: Int16List(16000 * 3), voiceIndex: 1);
      }
      final h = Harness(family: family);
      await h.controller.init();
      await tester.pumpWidget(KhmerTranslatorApp(controller: h.controller));
      await tester.pump();
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      return h;
    }

    Future<void> show(WidgetTester tester, Finder f) async {
      await tester.ensureVisible(f);
      await tester.pumpAndSettle();
    }

    testWidgets('family section lists people before conversation', (tester) async {
      await pumpSettings(tester, names: ['Mom', 'Dad']);
      final family = find.text('FAMILY', skipOffstage: false);
      final conversation = find.text('CONVERSATION', skipOffstage: false);
      expect(family, findsOneWidget);
      expect(tester.getTopLeft(family).dy, lessThan(tester.getTopLeft(conversation).dy));
      await show(tester, find.text('Mom'));
      expect(find.text('Mom'), findsOneWidget);
      expect(find.text('Dad', skipOffstage: false), findsOneWidget);
      expect(find.text('Last heard just now', skipOffstage: false), findsNWidgets(2));
      expect(find.text('Forget all voices', skipOffstage: false), findsOneWidget);
      expect(find.text(footer, skipOffstage: false), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('empty family shows a hint and no forget-all', (tester) async {
      await pumpSettings(tester);
      expect(find.text('Name someone in a conversation to remember them.', skipOffstage: false), findsOneWidget);
      expect(find.text('Forget all voices', skipOffstage: false), findsNothing);
    });

    testWidgets('rename from settings', (tester) async {
      final h = await pumpSettings(tester, names: ['Mom']);
      await show(tester, find.text('Mom'));
      await tester.tap(find.text('Mom'));
      await tester.pumpAndSettle();
      await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), '  Mother ');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(h.controller.family.people.single.name, 'Mother');
      expect(find.text('Mother', skipOffstage: false), findsOneWidget);
    });

    testWidgets('delete asks first', (tester) async {
      final h = await pumpSettings(tester, names: ['Mom', 'Dad']);
      await show(tester, find.byTooltip('Delete Mom'));
      await tester.tap(find.byTooltip('Delete Mom'));
      await tester.pumpAndSettle();
      expect(find.text('Delete Mom?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(h.controller.family.people.length, 2);
      await tester.tap(find.byTooltip('Delete Mom'));
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Delete')));
      await tester.pumpAndSettle();
      expect(h.controller.family.people.map((p) => p.name), ['Dad']);
    });

    testWidgets('deleting a linked person unlinks the live speaker', (tester) async {
      final family = FamilyStore.inMemory();
      final mom = await family.add(name: 'Mom', sample: Int16List(16000 * 3), voiceIndex: 2);
      final h = Harness(
        family: family,
        translation: [TranslatedSegment(speaker: 'NEW1', start: 0, end: 2, khmer: '', english: 'Hello')],
      );
      await h.controller.init();
      await tester.pumpWidget(KhmerTranslatorApp(controller: h.controller));
      await tester.pump();
      await h.controller.start();
      h.capture.chunkController.add(_chunk());
      await tester.pumpAndSettle();
      h.controller.pickPerson('S1', mom.id);
      await tester.pumpAndSettle();
      expect(h.controller.speaker('S1')!.personId, mom.id);
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      await show(tester, find.byTooltip('Delete Mom'));
      await tester.tap(find.byTooltip('Delete Mom'));
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Delete')));
      await tester.pumpAndSettle();
      expect(family.people, isEmpty);
      expect(h.controller.speaker('S1')!.personId, isNull);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.text('Is this Mom?'), findsNothing);
      await h.controller.stop();
    });

    testWidgets('forget all asks first and empties', (tester) async {
      final h = await pumpSettings(tester, names: ['Mom', 'Dad']);
      await show(tester, find.text('Forget all voices'));
      await tester.tap(find.text('Forget all voices'));
      await tester.pumpAndSettle();
      expect(find.text('Forget all saved voices?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(h.controller.family.people.length, 2);
      await tester.tap(find.text('Forget all voices'));
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Forget all voices')));
      await tester.pumpAndSettle();
      expect(h.controller.family.people, isEmpty);
      expect(find.text('Name someone in a conversation to remember them.', skipOffstage: false), findsOneWidget);
    });

    testWidgets('clear conversation text mentions saved family', (tester) async {
      tester.view.physicalSize = const Size(320, 560);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final h = Harness(
        translation: [TranslatedSegment(speaker: 'NEW1', start: 0, end: 2, khmer: '', english: 'Hello')],
      );
      await h.controller.init();
      await tester.pumpWidget(KhmerTranslatorApp(controller: h.controller));
      await tester.pump();
      await h.controller.start();
      h.capture.chunkController.add(_chunk());
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      await show(tester, find.text('Clear conversation'));
      await tester.tap(find.text('Clear conversation'));
      await tester.pumpAndSettle();
      expect(find.text('This deletes the saved conversation. Saved family names, voices and your fixes are kept.'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await h.controller.stop();
    });
  });

  for (final (name, size) in [
    ('small phone', const Size(360, 640)),
    ('narrow window', const Size(320, 560)),
  ]) {
    testWidgets('lays out without overflow with a pending prompt: $name', (tester) async {
      final (h, _) = await pumpWithGuess(tester);
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(find.text('Is this Mom?'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('No, not Mom'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await h.controller.stop();
    });
  }

  test('Windows permission text and speech-rate mapping', () {
    final h = Harness(platform: TargetPlatform.windows);
    expect(h.controller.micPermissionMessage, contains('Privacy & security › Microphone'));
    expect(Narrator.platformRateFor(0.5, TargetPlatform.android), closeTo(0.5, 1e-9));
    expect(Narrator.platformRateFor(0.5, TargetPlatform.windows), closeTo(0.5, 1e-9));
    expect(Narrator.platformRateFor(0, TargetPlatform.android), closeTo(0.3, 1e-9));
    expect(Narrator.platformRateFor(1, TargetPlatform.windows), closeTo(1.1, 1e-9));
  });

  test('voices are ranked English-only, alternating gender when known', () {
    final voices = Narrator.rankEnglishVoices([
      {'name': 'Microsoft David', 'locale': 'en-US', 'gender': 'male'},
      {'name': 'Microsoft Zira', 'locale': 'en-US', 'gender': 'female'},
      {'name': 'Microsoft Mark', 'locale': 'en-US', 'gender': 'male'},
      {'name': 'Microsoft Hazel', 'locale': 'en-GB', 'gender': 'female'},
      {'name': 'Microsoft Pierre', 'locale': 'fr-FR', 'gender': 'male'},
    ]);
    expect(voices.map((v) => v['name']), ['Microsoft David', 'Microsoft Zira', 'Microsoft Mark', 'Microsoft Hazel']);
  });

  for (final (name, size, platform) in [
    ('small phone', const Size(360, 640), TargetPlatform.android),
    ('desktop window', const Size(1400, 900), TargetPlatform.windows),
    ('narrow desktop window', const Size(420, 560), TargetPlatform.windows),
  ]) {
    testWidgets('lays out without overflow: $name', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final h = Harness(
        platform: platform,
        translation: [
          TranslatedSegment(speaker: 'NEW1', khmer: 'សួស្តី', english: 'Good morning, how much is this fish today?'),
          TranslatedSegment(speaker: 'NEW2', khmer: 'ម្ភៃពាន់រៀល', english: 'Twenty thousand riel.'),
        ],
      );
      await h.controller.init();
      await tester.pumpWidget(KhmerTranslatorApp(controller: h.controller));
      await tester.pump();
      await h.controller.start();
      h.capture.chunkController.add(_chunk());
      await tester.pumpAndSettle();
      expect(find.text('Twenty thousand riel.'), findsOneWidget);

      // Settings screen too.
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsOneWidget);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      await h.controller.stop();
      debugDefaultTargetPlatformOverride = null;
    });
  }

  test('narrator speaks queued lines one at a time and never calls stop when idle', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('flutter_tts');
    final calls = <String>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method == 'speak' ? 'speak:${call.arguments}' : call.method);
      if (call.method == 'getVoices') {
        return [
          {'name': 'en-us-x-a', 'locale': 'en-US'},
          {'name': 'en-gb-x-b', 'locale': 'en-GB'},
        ];
      }
      if (call.method == 'speak') {
        // Finish shortly after, like the platform's completion callback.
        Future<void>.delayed(const Duration(milliseconds: 5), () {
          messenger.handlePlatformMessage(
            'flutter_tts',
            const StandardMethodCodec().encodeMethodCall(const MethodCall('speak.onComplete')),
            (_) {},
          );
        });
      }
      return 1;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final narrator = Narrator();
    await narrator.stop(); // idle: must not reach the plugin
    expect(calls.where((c) => c == 'stop'), isEmpty);

    await narrator.init();
    final finished = <String>[];
    narrator.speak('one', 0, onDone: () => finished.add('one'));
    narrator.speak('two', 1, onDone: () => finished.add('two'));
    expect(narrator.isSpeaking, isTrue);
    expect(finished, isEmpty);
    while (narrator.isSpeaking) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(finished, ['one', 'two']);
    final speaks = calls.where((c) => c.startsWith('speak:')).toList();
    expect(speaks, ['speak:one', 'speak:two']);
    expect(calls.where((c) => c == 'setVoice').length, 2);
    narrator.dispose();
  });

  group('asking aloud', () {
    final t0 = DateTime(2030, 1, 1, 10);
    var now = t0;
    void at(int seconds) => now = t0.add(Duration(seconds: seconds));

    AudioChunk chunkNow() => AudioChunk(
          samples: Int16List.fromList(List.generate(16000 * 2, (i) => (i * 37) % 2000 - 1000)),
          startedAt: now,
        );

    /// A conversation where a new voice gets a prompt: "Is this Mom?" with [guess], else "Who is this?".
    Future<Harness> pumpAsk(
      WidgetTester tester, {
      bool me = true,
      RouteKind route = RouteKind.headphones,
      bool guess = true,
      bool hold = false,
      Size size = const Size(400, 800),
    }) async {
      now = t0;
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final family = FamilyStore.inMemory();
      if (guess) await family.add(name: 'Mom', sample: Int16List(16000 * 3), voiceIndex: 2);
      if (me) await family.setMe(Int16List.fromList(List.generate(16000 * 3, (i) => (i * 13) % 1000)));
      final h = Harness(
        family: family,
        clock: () => now,
        translation: [TranslatedSegment(speaker: 'NEW1', start: 0, end: 2, khmer: '', english: 'Hello')],
      );
      h.routes.route = OutputRoute(route, route == RouteKind.headphones ? 'Earbuds' : 'Phone speaker');
      h.narrator.holdLines = hold;
      h.translation.identifyResult = const IdentifyResult('P1', MatchConfidence.medium);
      await h.controller.init();
      await tester.pumpWidget(KhmerTranslatorApp(controller: h.controller));
      await tester.pump();
      await h.controller.start();
      h.capture.chunkController.add(chunkNow());
      await tester.pumpAndSettle();
      return h;
    }

    Future<void> hear(WidgetTester tester, Harness h, String speaker, String english) async {
      h.translation.result = [TranslatedSegment(speaker: speaker, start: 0, end: 1, khmer: '', english: english)];
      h.capture.chunkController.add(chunkNow());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }

    testWidgets('asks aloud only with earbuds and a Me voice', (tester) async {
      final h = await pumpAsk(tester);
      final c = h.controller;
      expect(find.text('Is this Mom?'), findsOneWidget);
      expect(h.narrator.spoken, hasLength(2));
      expect(h.narrator.spoken.last, 'Is this Mom?');
      expect(c.recognizer.answerMode, AnswerMode.meOnly);

      at(3);
      await hear(tester, h, 'S0', 'Yes');
      await tester.pumpAndSettle();
      expect(c.speaker('S1')!.name, 'Mom');
      expect(c.utterances, hasLength(1));
      expect(h.narrator.spoken.last, 'Okay, Mom');
      expect(h.narrator.spoken.where((l) => l.contains(' is Mom')), isEmpty);
      expect(find.text('Is this Mom?'), findsNothing);
      await c.stop();
    });

    for (final (name, me, route) in [
      ('phone speaker', true, RouteKind.speaker),
      ('no Me voice', false, RouteKind.headphones),
    ]) {
      testWidgets('does not ask aloud: $name', (tester) async {
        final h = await pumpAsk(tester, me: me, route: route);
        expect(find.text('Is this Mom?'), findsOneWidget);
        expect(h.narrator.spoken, isNot(contains('Is this Mom?')));
        expect(h.controller.recognizer.answerMode, AnswerMode.none);
        await h.controller.stop();
      });
    }

    testWidgets('question waits for narration to finish', (tester) async {
      final h = await pumpAsk(tester, hold: true);
      final c = h.controller;
      // Queued after the translation, never over it.
      expect(h.narrator.spoken, hasLength(2));
      expect(h.narrator.spoken.last, 'Is this Mom?');
      expect(c.recognizer.answerMode, AnswerMode.none);

      at(4);
      h.narrator.finishAll();
      expect(c.recognizer.answerMode, AnswerMode.meOnly);

      // "No": "Who is this?" is asked, and its window runs from when that question ends.
      at(5);
      await hear(tester, h, 'S0', 'No');
      expect(c.recognizer.stateOf('S1'), RecognitionState.whoIsThis);
      expect(h.narrator.spoken.last, 'Who is this?');
      at(20);
      h.narrator.finishAll();
      at(28);
      await hear(tester, h, 'S0', "It's Uncle Dara");
      await tester.pumpAndSettle();
      expect(c.utterances, hasLength(1));
      expect(c.speaker('S1')!.name, 'Uncle Dara');
      expect(h.narrator.spoken.last, 'Saved Uncle Dara');
      expect(h.narrator.spoken.where((l) => l.startsWith('Who is this?')), hasLength(1));
      await c.stop();
    });

    testWidgets('mic button opens any-voice window and shows pulse', (tester) async {
      final h = await pumpAsk(tester, me: false, route: RouteKind.speaker);
      final c = h.controller;
      await c.stop();
      await tester.pump();
      const pulse = ValueKey('answer-mic-pulse');
      expect(find.byKey(pulse), findsNothing);

      await tester.tap(find.byTooltip('Answer by voice'));
      await tester.pump();
      expect(c.isListening, isTrue);
      expect(c.recognizer.answerMode, AnswerMode.anyVoice);
      expect(find.byKey(pulse), findsOneWidget);

      at(2);
      await hear(tester, h, 'NEW2', 'Yes');
      await tester.pumpAndSettle();
      expect(c.speaker('S1')!.personId, c.family.people.single.id);
      expect(c.utterances, hasLength(1));
      expect(find.byKey(pulse), findsNothing);
      await c.stop();
    });

    testWidgets('mic pulse stops when the window runs out', (tester) async {
      final h = await pumpAsk(tester, me: false, route: RouteKind.speaker);
      await tester.tap(find.byTooltip('Answer by voice'));
      await tester.pump();
      expect(find.byKey(const ValueKey('answer-mic-pulse')), findsOneWidget);
      at(9);
      await tester.pump(const Duration(seconds: 9));
      expect(find.byKey(const ValueKey('answer-mic-pulse')), findsNothing);
      await h.controller.stop();
    });

    testWidgets('name field mic fills the field', (tester) async {
      final h = await pumpAsk(tester, me: false, route: RouteKind.speaker, guess: false);
      final c = h.controller;
      await tester.tap(find.text('Who is this? ›'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Say the name'));
      await tester.pump();
      expect(c.recognizer.answerMode, AnswerMode.anyVoice);

      at(2);
      await hear(tester, h, 'NEW2', "It's Grandma");
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.widgetWithText(TextField, 'Grandma'), findsOneWidget);
      expect(c.utterances, hasLength(1));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(c.speaker('S1')!.name, 'Grandma');
      await c.stop();
    });

    for (final close in ['Cancel', 'Save']) {
      testWidgets('closing the sheet ($close) ends its name-field window', (tester) async {
        final h = await pumpAsk(tester, me: false, route: RouteKind.speaker, guess: false);
        final c = h.controller;
        await tester.tap(find.text('Who is this? ›'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Say the name'));
        await tester.pump();
        expect(c.recognizer.answerMode, AnswerMode.anyVoice);
        if (close == 'Save') await tester.enterText(find.byType(TextField), 'Grandma');
        await tester.tap(find.text(close));
        await tester.pumpAndSettle();
        expect(c.recognizer.answerMode, AnswerMode.none);

        at(2); // still inside the 8 s
        await hear(tester, h, 'S1', 'Good morning');
        await tester.pumpAndSettle();
        expect(c.utterances, hasLength(2));
        expect(find.text('Good morning'), findsOneWidget);
        await c.stop();
      });
    }

    testWidgets('no Me voice shows tip once', (tester) async {
      const tip = 'Teach the app your voice to answer out loud';
      final h = await pumpAsk(tester, me: false, size: const Size(320, 560));
      final c = h.controller;
      expect(find.text(tip), findsOneWidget);
      expect(c.settings.meVoiceTipShown, isTrue);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text(tip));
      await tester.pumpAndSettle();
      expect(find.text('Teach my voice', skipOffstage: false), findsOneWidget);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.text(tip), findsNothing);

      c.clearConversation();
      at(30);
      h.capture.chunkController.add(chunkNow());
      await tester.pumpAndSettle();
      expect(find.text('Is this Mom?'), findsOneWidget);
      expect(find.text(tip), findsNothing);
      await c.stop();
    });

    testWidgets('teach my voice saves Me', (tester) async {
      tester.view.physicalSize = const Size(320, 560);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final h = Harness(
        translation: [TranslatedSegment(speaker: 'NEW1', start: 0, end: 2, khmer: '', english: 'Hello')],
      );
      final c = h.controller;
      await c.init();
      await tester.pumpWidget(KhmerTranslatorApp(controller: c));
      await tester.pump();
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Teach my voice'));
      await tester.pumpAndSettle();
      expect(find.text('Talk normally in English for about 5 seconds.'), findsOneWidget);
      expect(find.text('Remove my voice'), findsNothing);
      await tester.tap(find.text('Teach my voice'));
      await tester.pump();
      expect(h.capture.running, isTrue);
      expect(c.isListening, isFalse);

      final long = Int16List.fromList(List.generate(16000 * 3, (i) => (i * 7) % 1500));
      h.capture.chunkController.add(AudioChunk(samples: Int16List(16000), startedAt: DateTime(2030)));
      h.capture.chunkController.add(AudioChunk(samples: long, startedAt: DateTime(2030)));
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      expect(h.capture.running, isFalse);
      expect(c.family.me, isNotNull);
      expect(c.family.me!.sample.length, long.length);
      expect(c.speakers.meSpeakerId, 'S0');
      expect(c.utterances, isEmpty); // the sample was not translated
      expect(find.text('Re-teach my voice'), findsOneWidget);

      await tester.ensureVisible(find.text('Remove my voice'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove my voice'));
      await tester.pumpAndSettle();
      expect(c.family.me, isNull);
      expect(find.text('Teach my voice'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

