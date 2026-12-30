import 'dart:math' as math;
import 'dart:typed_data';

import 'combine_listeners.dart';

/// One step of the search: the most likely next words after [last] at
/// position [position], with their scores and the end-of-sentence score.
typedef CarefulStep = Future<({List<int> ids, List<double> values, double end})> Function(
    int last, int position);

const _ni = -1e30;

double _la(double a, double b) {
  if (a < b) {
    final t = a;
    a = b;
    b = t;
  }
  return b <= _ni / 2 ? a : a + math.log(1 + math.exp(b - a));
}

/// Searches the kept frames for the best word sequence, one word at a time.
Future<List<int>> carefulSearch(
  HeardFrames frames,
  CarefulStep step, {
  int blank = 0,
  int end = 1,
  int limit = 256,
  bool Function()? isCancelled,
}) async {
  final lp = frames.logProbs;
  final vocab = frames.vocabSize;
  final t0 = frames.frames;
  double lpAt(int t, int c) => lp[t * vocab + c];
  if (t0 == 0) return [];
  final seq = <int>[];
  var rn = Float64List(t0)..fillRange(0, t0, _ni);
  var rb = Float64List(t0);
  var s = 0.0;
  for (var t = 0; t < t0; t++) {
    s += lpAt(t, blank);
    rb[t] = s;
  }
  var dec = 0.0;
  double? best;
  var bestSeq = <int>[];
  var last = end; // the start mark has the same id as the end mark
  for (var i = 0; i < math.min(limit, t0); i++) {
    if (isCancelled?.call() == true) return [];
    final st = await step(last, i);
    final ids = st.ids;
    final vals = st.values;
    final ev = st.end;
    final endScore = 0.25 * _la(rn[t0 - 1], rb[t0 - 1]) + 0.75 * (dec + ev);
    if (best == null || endScore > best) {
      best = endScore;
      bestSeq = List.of(seq);
    }
    ({double sc, int c, double v})? pick;
    for (var k = 0; k < ids.length; k++) {
      final c = ids[k];
      final v = vals[k];
      if (c == end || c == blank) continue;
      var psi = _ni;
      for (var t = i; t < t0; t++) {
        final double phi;
        if (i == 0) {
          phi = t == 0 ? 0.0 : rb[t - 1];
        } else if (t == 0) {
          phi = _ni;
        } else {
          phi = c == last ? rb[t - 1] : _la(rb[t - 1], rn[t - 1]);
        }
        psi = _la(psi, phi + lpAt(t, c));
      }
      if (psi <= -1e20) continue;
      final sc = 0.25 * psi + 0.75 * (dec + v);
      if (pick == null || sc > pick.sc) pick = (sc: sc, c: c, v: v);
    }
    if (pick == null || pick.sc < best) break;
    final c = pick.c;
    final v = pick.v;
    final n = Float64List(t0)..fillRange(0, t0, _ni);
    final b = Float64List(t0)..fillRange(0, t0, _ni);
    for (var t = i; t < t0; t++) {
      final double phi;
      if (i == 0) {
        phi = t == 0 ? 0.0 : rb[t - 1];
      } else if (t == 0) {
        phi = _ni;
      } else {
        phi = c == last ? rb[t - 1] : _la(rb[t - 1], rn[t - 1]);
      }
      n[t] = _la(t == 0 ? _ni : n[t - 1], phi) + lpAt(t, c);
      b[t] = (t == 0 ? _ni : _la(b[t - 1], n[t - 1])) + lpAt(t, blank);
    }
    rn = n;
    rb = b;
    seq.add(c);
    dec += v;
    last = c;
  }
  return bestSeq;
}