import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/ondevice/nllb_tokenizer.dart';
import 'package:khmer_translator/ai/ondevice/nllb_translator.dart';

const _tokenizerJson = '''
{"model":{"vocab":{"▁hello":4,"▁world":5,"▁goodbye":6,"▁":7,"h":8,"e":9,"l":10,"o":11,"w":12,"r":13,"d":14,"g":15,"b":16,"y":17,"▁\u1797\u17B6\u1793":20,"\u1797":21,"\u17B6":22,"\u1793":23},"merges":[]}}
''';

class FakeSession implements NllbSession {
  FakeSession(this._script);

  final List<int> _script;
  final List<List<int>> seenDecoderIds = [];
  int closed = 0;
  bool throwAfterFirst = false;
  int _calls = 0;

  @override
  Future<int> nextToken(List<int> decoderIds) async {
    seenDecoderIds.add(List.of(decoderIds));
    _calls++;
    if (throwAfterFirst && _calls > 1) {
      throw StateError('boom');
    }
    return _script[_calls - 1];
  }

  @override
  Future<void> close() async {
    closed++;
  }
}

class FakeModel implements NllbModel {
  FakeModel(this._script, {this.throwAfterFirst = false});

  final List<int> _script;
  final bool throwAfterFirst;
  int startCalls = 0;
  List<int>? lastInputIds;
  FakeSession? lastSession;

  @override
  Future<NllbSession> start(List<int> inputIds) async {
    startCalls++;
    lastInputIds = inputIds;
    lastSession = FakeSession(_script)..throwAfterFirst = throwAfterFirst;
    return lastSession!;
  }
}

void main() {
  late NllbTokenizer tokenizer;

  setUp(() {
    tokenizer = NllbTokenizer.fromJson(_tokenizerJson);
  });

  test('normal stop at eos', () async {
    final model = FakeModel([4, 5, NllbTokenizer.eosId]);
    final translator = NllbTranslator(tokenizer, model);

    final result = await translator.translate('hello');

    expect(result, 'hello world');
    expect(model.startCalls, 1);
    // Encoder input includes language id and end id.
    expect(model.lastInputIds, [
      NllbTokenizer.khmerId,
      7, // ▁
      8, // h
      9, // e
      10, // l
      10, // l
      11, // o
      NllbTokenizer.eosId,
    ]);
    // Decoder starts with [eos, english].
    expect(model.lastSession!.seenDecoderIds.first,
        [NllbTokenizer.eosId, NllbTokenizer.englishId]);
    expect(model.lastSession!.closed, 1);
  });

  test('length limit stops generation', () async {
    // Input "hello" encodes to 8 ids -> max = min(200, 2*8+20) = 36.
    // A period-5 pattern avoids the loop detector.
    final pattern = [4, 5, 6, 4, 5];
    final script = List.generate(40, (i) => pattern[i % 5]);
    final model = FakeModel(script);
    final translator = NllbTranslator(tokenizer, model);

    final result = await translator.translate('hello');

    final session = model.lastSession!;
    expect(session.seenDecoderIds.length, 36);
    // 36 generated tokens of the pattern, no eos reached.
    expect(script.take(36).toList(), isNotEmpty);
    expect(result, tokenizer.decode(script.take(36).toList()));
    expect(session.closed, 1);
  });

  test('loop cut keeps one copy of the repeated block', () async {
    // 4 repeats of [4,5,6] then eos; loop detector must fire at 12 tokens.
    final model = FakeModel(
        [4, 5, 6, 4, 5, 6, 4, 5, 6, 4, 5, 6, NllbTokenizer.eosId]);
    final translator = NllbTranslator(tokenizer, model);

    final result = await translator.translate('hello');

    expect(result, 'hello world goodbye');
    final session = model.lastSession!;
    // Stopped right after the loop was detected: 12 tokens, eos never drawn.
    expect(session.seenDecoderIds.length, 12);
    expect(session.closed, 1);
  });

  test('empty input does not call the model', () async {
    final model = FakeModel([]);
    final translator = NllbTranslator(tokenizer, model);

    expect(await translator.translate(''), '');
    expect(await translator.translate('   '), '');
    expect(await translator.translate('\u200B\u200B'), '');
    expect(model.startCalls, 0);
  });

  test('session closed when nextToken throws', () async {
    final model = FakeModel([4, 5, NllbTokenizer.eosId], throwAfterFirst: true);
    final translator = NllbTranslator(tokenizer, model);

    await expectLater(translator.translate('hello'), throwsStateError);
    final session = model.lastSession!;
    expect(session.seenDecoderIds.length, 2); // first call ok, second throws
    expect(session.closed, 1);
  });

  test('translateToKhmer uses english source id and khmer decoder start', () async {
    final model = FakeModel([20, 21, 22, 23, NllbTokenizer.eosId]);
    final translator = NllbTranslator(tokenizer, model);

    final result = await translator.translateToKhmer('hello');

    // Decoded from the fake vocab: ▁ភា + ន + ភា + ន -> "ភានភាន" (sentinel -> space, trimmed).
    expect(result, '\u1797\u17B6\u1793\u1797\u17B6\u1793');
    expect(model.startCalls, 1);
    // Encoder input starts with the english source id.
    expect(model.lastInputIds, [
      NllbTokenizer.englishId,
      7, // ▁
      8, // h
      9, // e
      10, // l
      10, // l
      11, // o
      NllbTokenizer.eosId,
    ]);
    // Decoder starts with [eos, khmer].
    expect(model.lastSession!.seenDecoderIds.first,
        [NllbTokenizer.eosId, NllbTokenizer.khmerId]);
    expect(model.lastSession!.closed, 1);
  });

  test('translateToKhmer empty input does not call the model', () async {
    final model = FakeModel([]);
    final translator = NllbTranslator(tokenizer, model);

    expect(await translator.translateToKhmer(''), '');
    expect(await translator.translateToKhmer('   '), '');
    expect(await translator.translateToKhmer('\u200B\u200B'), '');
    expect(model.startCalls, 0);
  });

  test('translateToKhmer translates one sentence at a time', () async {
    Future<int> sentences(String english) async {
      final model = FakeModel([20, NllbTokenizer.eosId]);
      await NllbTranslator(tokenizer, model).translateToKhmer(english);
      return model.startCalls;
    }

    expect(await sentences('Hello. How are you? Good!'), 3);
    expect(await sentences('He said, "Hello." I left.'), 2);
    expect(await sentences('Dr. Lee and J. Smith paid 3.5 dollars.'), 1);
    expect(await sentences('hello'), 1);

    // Sentences joined with commas, as speech recognition writes them.
    expect(await sentences('Dinner is ready, please wash your hands'), 2);
    expect(await sentences('He is five years old, he plays, where do you live?'), 2);
    expect(await sentences('When asked, Mike talks a lot, I was getting ready'), 2);
    expect(await sentences('If it rains tomorrow, we will stay home'), 1);
    expect(await sentences('Yes, I am'), 1);
    expect(await sentences('We bought rice, fish, eggs and bananas'), 1);
  });

  test('translateToKhmer partials grow and include the first sentence', () async {
    final model = FakeModel([20, NllbTokenizer.eosId]);
    final partials = <String>[];
    final result = await NllbTranslator(tokenizer, model)
        .translateToKhmer('Hello there. How are you?', onPartial: partials.add);
    expect(result, '\u1797\u17B6\u1793 \u1797\u17B6\u1793');
    expect(partials, ['\u1797\u17B6\u1793', '\u1797\u17B6\u1793 \u1797\u17B6\u1793']);
  });

  test('translateToKhmer cancel between sentences throws TranslationCancelled',
      () async {
    final model = FakeModel([20, NllbTokenizer.eosId]);
    var sentences = 0;
    expect(
      () => NllbTranslator(tokenizer, model)
          .translateToKhmer('Hello there. How are you?',
              isCancelled: () => ++sentences > 1),
      throwsA(isA<TranslationCancelled>()),
    );
    expect(model.startCalls, 1); // the second sentence never started
  });

  test('translateToKhmer keeps loop detection', () async {
    // 4 repeats of [20,21,22] then eos; loop detector must fire at 12 tokens.
    final model = FakeModel(
        [20, 21, 22, 20, 21, 22, 20, 21, 22, 20, 21, 22, NllbTokenizer.eosId]);
    final translator = NllbTranslator(tokenizer, model);

    final result = await translator.translateToKhmer('hello');

    expect(result, '\u1797\u17B6\u1793\u1797\u17B6');
    final session = model.lastSession!;
    expect(session.seenDecoderIds.length, 12);
    expect(session.closed, 1);
  });
}