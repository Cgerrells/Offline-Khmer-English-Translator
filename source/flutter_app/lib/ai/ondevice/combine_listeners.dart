import 'dart:typed_data';

/// Port of the combining part of `fuse_v2.py`: merges the two Khmer
/// listeners' texts piece by piece, choosing at each place where they differ
/// the piece that both sound models together find more likely.

/// Characters ignored when comparing texts and when building the spelling
/// table. Port of `IG` from `fuse_v2.py`.
final Set<int> _ignoredChars = <int>{
  0x20, // space
  0x200B, // zero width space
  0x17D4, // Khmer full stop
  0x17D5, // Khmer end of text
  0x3F, // ?
  0x21, // !
  0x2E, // .
  0x2C, // ,
  0x22, // "
  0x27, // '
  0x28, // (
  0x29, // )
  0x2D, // -
  0x00AB, // <<
  0x00BB, // >>
  0x201C, // left double quote
  0x201D, // right double quote
};

/// Removes the ignored characters. Port of `cl` from `fuse_v2.py`.
String cleanText(String t) {
  final sb = StringBuffer();
  for (var i = 0; i < t.length; i++) {
    final c = t.codeUnitAt(i);
    if (!_ignoredChars.contains(c)) sb.writeCharCode(c);
  }
  return sb.toString();
}

/// Splits text into spelling clusters: a Khmer consonant with its following
/// subscripts and dependent vowels, or a single character. Port of `clusters`
/// from `fuse_v2.py`.
List<String> clusterText(String s) {
  final out = <String>[];
  var i = 0;
  final n = s.length;
  while (i < n) {
    final c = s.codeUnitAt(i);
    if (c >= 0x1780 && c <= 0x17B3) {
      var j = i + 1;
      while (j < n) {
        final d = s.codeUnitAt(j);
        if (d == 0x17D2 && j + 1 < n) {
          final e = s.codeUnitAt(j + 1);
          if (e >= 0x1780 && e <= 0x17B3) {
            j += 2;
            continue;
          }
        }
        if ((d >= 0x17B4 && d <= 0x17D1) || d == 0x17D3) {
          j++;
          continue;
        }
        break;
      }
      out.add(s.substring(i, j));
      i = j;
    } else {
      out.add(s[i]);
      i++;
    }
  }
  return out;
}

/// A vocabulary prepared for spelling: token -> id for tokens [cleanText]
/// leaves unchanged, the list of silent ids, and the longest token. Port of
/// `prep` from `fuse_v2.py`.
class SpellingTable {
  SpellingTable(List<String> tokens, {required this.blank, required this.special}) {
    final sil = <int>[blank];
    final dict = <String, int>{};
    var mx = 0;
    for (var i = 0; i < tokens.length; i++) {
      if (special.contains(i)) continue;
      final t = tokens[i];
      final c = cleanText(t);
      if (c == t && c.isNotEmpty) {
        dict[c] = i;
        if (t.length > mx) mx = t.length;
      } else if (c.isEmpty) {
        sil.add(i);
      }
    }
    _dict = dict;
    _silent = sil;
    _maxLen = mx;
  }

  final int blank;
  final Set<int> special;

  late final Map<String, int> _dict;
  late final List<int> _silent;
  late final int _maxLen;

  /// Token -> id for tokens unchanged by [cleanText].
  Map<String, int> get dict => _dict;

  /// The blank id plus the ids that spell nothing.
  List<int> get silent => _silent;

  /// Length of the longest token.
  int get maxLen => _maxLen;
}

/// The frames of one listener that carry sound: only the frames whose blank
/// log-probability is below -0.005, with the blank log-probabilities of those
/// frames.
class HeardFrames {
  HeardFrames(this.logProbs, this.frames, this.vocabSize);

  /// Builds [HeardFrames] from all frames of a listener's log-probabilities
  /// (row-major, `frames * vocabSize` values), keeping only the frames whose
  /// blank log-probability is below -0.005.
  static HeardFrames keep(
    Float32List logProbs,
    int frames,
    int vocabSize,
    int blank,
  ) {
    final kept = <int>[];
    for (var t = 0; t < frames; t++) {
      final row = t * vocabSize;
      if (logProbs[row + blank] < -0.005) kept.add(t);
    }
    final out = Float32List(kept.length * vocabSize);
    for (var k = 0; k < kept.length; k++) {
      out.setRange(k * vocabSize, (k + 1) * vocabSize,
          logProbs, kept[k] * vocabSize);
    }
    return HeardFrames(out, kept.length, vocabSize);
  }

  /// Row-major log-probabilities of the kept frames.
  final Float32List logProbs;

  /// Number of kept frames.
  final int frames;

  /// Vocabulary size (number of columns per frame).
  final int vocabSize;
}

/// Total log-probability of spelling [s] with the listener's kept frames,
/// without the constant part (the same for every candidate). Port of `score`
/// and `fwdv` from `fuse_v2.py`: Viterbi over the spellings of [s], with a
/// blank between two equal tokens in a row.
double spellingScore(HeardFrames f, SpellingTable t, String s) {
  if (s.isEmpty) return -1e9;
  final dict = t.dict;
  final mx = t.maxLen;
  final n = s.length;
  final src = <int>[];
  final dst = <int>[];
  final tid = <int>[];
  for (var j = 1; j <= n; j++) {
    for (var i = j - mx; i < j; i++) {
      if (i < 0) i = 0;
      final q = dict[s.substring(i, j)];
      if (q != null) {
        src.add(i);
        dst.add(j);
        tid.add(q);
      }
    }
  }
  final E = src.length;
  if (E == 0) return -1e9;

  // Edge before an edge to the same position with a different token.
  final pre = List<int>.filled(E, -1);
  final at = <int, int>{};
  for (var e = 0; e < E; e++) {
    at[dst[e] * 1000003 + tid[e]] = e;
  }
  for (var e = 0; e < E; e++) {
    final p = at[src[e] * 1000003 + tid[e]];
    if (p != null) pre[e] = p;
  }

  const ni = -1e30;
  final T = f.frames;
  final V = f.vocabSize;
  final lp = f.logProbs;
  final sil = t.silent;
  final ns = sil.length;
  final nb = Float64List(E);
  final bl = Float64List(n + 1);
  final tot = Float64List(n + 1);
  final newE = Float64List(E);
  nb.fillRange(0, E, ni);
  bl.fillRange(0, n + 1, ni);
  bl[0] = 0.0;
  for (var t2 = 0; t2 < T; t2++) {
    final row = t2 * V;
    tot.setRange(0, n + 1, bl);
    for (var e = 0; e < E; e++) {
      final d = dst[e];
      if (nb[e] > tot[d]) tot[d] = nb[e];
    }
    for (var e = 0; e < E; e++) {
      var v = tot[src[e]];
      if (pre[e] >= 0) {
        v = bl[src[e]];
        final sId = src[e];
        for (var g = 0; g < E; g++) {
          if (dst[g] == sId && tid[g] != tid[e] && nb[g] > v) v = nb[g];
        }
      }
      var best = nb[e];
      if (v > best) best = v;
      newE[e] = best + lp[row + tid[e]];
    }
    for (var j = 0; j <= n; j++) {
      var s = 0.0;
      for (var k = 0; k < ns; k++) {
        final val = lp[row + sil[k]];
        if (k == 0 || val > s) s = val;
      }
      bl[j] = tot[j] + s;
    }
    nb.setRange(0, E, newE);
  }
  var r = bl[n];
  for (var e = 0; e < E; e++) {
    if (dst[e] == n && nb[e] > r) r = nb[e];
  }
  return r;
}

/// One alignment step: equal or changed, with the character ranges of the two
/// texts it covers. Port of the ops of `align` from `fuse_v2.py`.
class _Op {
  const _Op(this.equal, this.a0, this.a1, this.b0, this.b1);

  final bool equal;
  final int a0;
  final int a1;
  final int b0;
  final int b1;
}

/// Levenshtein backtrace of the two texts' clusters; runs of changes become
/// one op. Port of `align` from `fuse_v2.py`. Tie-breaking order: diagonal,
/// then up, then left.
List<_Op> _alignClusters(List<String> a, List<String> b) {
  final n = a.length;
  final m = b.length;
  final d = List<List<int>>.generate(n + 1, (_) => List<int>.filled(m + 1, 0));
  for (var i = 0; i <= n; i++) {
    d[i][0] = i;
  }
  for (var j = 0; j <= m; j++) {
    d[0][j] = j;
  }
  for (var i = 1; i <= n; i++) {
    for (var j = 1; j <= m; j++) {
      final cost = a[i - 1] == b[j - 1] ? 0 : 1;
      var v = d[i - 1][j - 1] + cost;
      if (d[i - 1][j] + 1 < v) v = d[i - 1][j] + 1;
      if (d[i][j - 1] + 1 < v) v = d[i][j - 1] + 1;
      d[i][j] = v;
    }
  }
  final ops = <_Op>[];
  var i = n;
  var j = m;
  while (i > 0 || j > 0) {
    if (i > 0 && j > 0 && d[i][j] == d[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)) {
      i--;
      j--;
      ops.add(_Op(a[i] == b[j], i, i + 1, j, j + 1));
    } else if (i > 0 && d[i][j] == d[i - 1][j] + 1) {
      i--;
      ops.add(_Op(false, i, i + 1, j, j));
    } else {
      j--;
      ops.add(_Op(false, i, i, j, j + 1));
    }
  }
  final out = <_Op>[];
  for (final op in ops.reversed) {
    if (out.isNotEmpty && out.last.equal == op.equal) {
      final last = out.removeLast();
      out.add(_Op(op.equal, last.a0, op.a1, last.b0, op.b1));
    } else {
      out.add(op);
    }
  }
  return out;
}

/// Merges the two listeners' texts: at each place where they differ, the
/// piece that both sound models together find more likely wins. Port of
/// `fuse` from `fuse_v2.py` with w = 0.45 and the single best start.
/// [sota] and [krama] are the texts as the listeners wrote them; the
/// [sotaFrames]/[kramaFrames] are their kept frames and the tables their
/// vocabularies prepared for spelling.
String combineHeard({
  required String sota,
  required String krama,
  required HeardFrames sotaFrames,
  required HeardFrames kramaFrames,
  required SpellingTable sotaTable,
  required SpellingTable kramaTable,
}) {
  final a = cleanText(sota);
  final b = cleanText(krama);
  if (a.isEmpty) return b;
  if (b.isEmpty) return a;

  const w = 0.45;
  final cache = <String, double>{};
  double total(String s) => cache.putIfAbsent(
      s, () => spellingScore(sotaFrames, sotaTable, s) * w +
          spellingScore(kramaFrames, kramaTable, s) * (1 - w));

  final ops = _alignClusters(clusterText(a), clusterText(b));
  if (ops.isEmpty) return a;
  final clustersA = clusterText(a);
  final clustersB = clusterText(b);

  String pick(List<bool> ch) {
    final sb = StringBuffer();
    for (var i = 0; i < ops.length; i++) {
      final o = ops[i];
      if (ch[i] && !o.equal) {
        sb.write(clustersB.sublist(o.b0, o.b1).join());
      } else {
        sb.write(clustersA.sublist(o.a0, o.a1).join());
      }
    }
    return sb.toString();
  }

  // The single best start: the listener whose text scores better together.
  final st = total(b) > total(a);

  final ch = List<bool>.filled(ops.length, st);
  var sc = total(pick(ch));
  for (var round = 0; round < 2; round++) {
    var ok = false;
    for (var i = 0; i < ops.length; i++) {
      if (ops[i].equal) continue;
      ch[i] = !ch[i];
      final z = total(pick(ch));
      if (z > sc) {
        sc = z;
        ok = true;
      } else {
        ch[i] = !ch[i];
      }
    }
    if (!ok) break;
  }
  return pick(ch);
}