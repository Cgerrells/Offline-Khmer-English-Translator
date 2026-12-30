import 'dart:math' as math;
import 'dart:typed_data';

/// Runs the "who talks" model on one 10 s window of mono 16 kHz samples.
///
/// The window is always exactly 160000 samples (padded with zeros when the
/// clip is shorter). The result is flat log-probabilities, frames x 7: one
/// row of 7 class scores per 270-sample frame.
typedef WhoTalks = Future<Float32List> Function(Float32List window);

/// Runs the speech separation model on a mixed clip and returns two voices,
/// each as long as the input.
typedef SeparateVoices = Future<List<Float32List>> Function(Float32List mixed);

/// One person's sound track: the samples, plus where they start in the clip.
class PersonTrack {
  const PersonTrack(this.samples, this.start);

  /// The person's samples, normalised to a peak of 0.5.
  final Float32List samples;

  /// Offset of [samples] inside the original clip.
  final int start;
}

/// Finds two people talking in one clip and returns one sound track per
/// person.
///
/// The clip is scanned with overlapping 10 s windows of the "who talks"
/// model. Each window gives per-frame probabilities for three people; the
/// overlapping parts are aligned by trying every assignment of the new
/// window's rows to the old ones and keeping the best. The two people with
/// the most speech frames are kept, short gaps are filled and short blips
/// dropped. Where both people talk at once, the clip is cut around the
/// overlap and handed to the separation model; the two separated voices are
/// matched to the two people by energy and written into the tracks. Each
/// track is then scaled so its loudest sample is 0.5.
class OverlapSplitter {
  OverlapSplitter({required this.whoTalks, required this.separate});

  /// The "who talks" model, one 10 s window at a time.
  final WhoTalks whoTalks;

  /// The separation model, mixed clip in, two voices out.
  final SeparateVoices separate;

  /// One frame of the who-talks model: 270 samples at 16 kHz.
  static const int frame = 270;

  /// The who-talks model window: 10 s at 16 kHz.
  static const int window = 160000;

  /// How far the window moves between calls: 4.995 s at 16 kHz.
  static const int step = 79920;

  /// Which people each of the 7 model classes stands for.
  static const List<List<int>> _classes = [
    [],
    [0],
    [1],
    [2],
    [0, 1],
    [0, 2],
    [1, 2],
  ];

  /// Splits [x] into one track per person, or null when the clip does not
  /// hold two people.
  Future<List<Float32List>?> tracks(Float32List x) async {
    final n = x.length;
    final nf = n ~/ frame;
    if (nf == 0) return null; // nothing to look at

    final rows = await _who(x, nf);

    // Keep the two rows with the most speech frames, most first. Ties keep
    // the lower row index first.
    final counts = [0, 0, 0];
    for (var r = 0; r < 3; r++) {
      for (var i = 0; i < nf; i++) {
        if (rows[r][i]) counts[r]++;
      }
    }
    final order = [0, 1, 2]
      ..sort((p, q) {
        final byCount = counts[q].compareTo(counts[p]);
        return byCount != 0 ? byCount : p.compareTo(q);
      });
    var kept = [_tidy(rows[order[0]], 12), _tidy(rows[order[1]], 12)];

    // The second person must speak at least 0.4 s, or there is no second
    // person to split off.
    var second = 0;
    for (final v in kept[1]) {
      if (v) second++;
    }
    if (second * frame / 16000 < 0.4) return null;

    final both = List.generate(nf, (i) => kept[0][i] && kept[1][i]);

    // Each frame repeated [frame] times; samples after the last frame take
    // the last frame's value.
    Float32List up(List<bool> b) {
      final out = Float32List(n);
      for (var i = 0; i < nf; i++) {
        if (b[i]) {
          final s = i * frame;
          out.setRange(s, math.min(s + frame, n), x, s);
        }
      }
      for (var t = nf * frame; t < n; t++) {
        out[t] = b[nf - 1] ? x[t] : 0;
      }
      return out;
    }

    final out = [
      up(List.generate(nf, (i) => kept[0][i] && !kept[1][i])),
      up(List.generate(nf, (i) => kept[1][i] && !kept[0][i])),
    ];

    // Every overlap longer than 5 frames goes to the separation model.
    var i = 0;
    while (i < nf) {
      if (!both[i]) {
        i++;
        continue;
      }
      var j = i;
      while (j < nf && both[j]) {
        j++;
      }
      final k = i;
      final e = j;
      i = j;
      if (e - k <= 5) continue;

      final u = math.max(0, k * frame - 24000);
      final v = math.min(n, e * frame + 24000);
      final y = await separate(Float32List.sublistView(x, u, v));
      await Future<void>.delayed(Duration.zero);

      // Energy of each separated voice over the samples that belong to each
      // person alone. Samples past the last frame do not count.
      final en = [
        [0.0, 0.0],
        [0.0, 0.0],
      ];
      for (var s = 0; s < 2; s++) {
        for (var r = 0; r < 2; r++) {
          final voice = y[r];
          for (var t = u; t < v; t++) {
            final fr = t ~/ frame;
            if (fr < nf && kept[s][fr] && !kept[1 - s][fr]) {
              en[s][r] += voice[t - u] * voice[t - u];
            }
          }
        }
      }
      var v0 = y[0];
      var v1 = y[1];
      if (en[0][0] + en[1][1] < en[0][1] + en[1][0]) {
        final tmp = v0;
        v0 = v1;
        v1 = tmp;
      }
      for (var s = 0; s < 2; s++) {
        final voice = s == 0 ? v0 : v1;
        final dst = k * frame;
        out[s].setRange(dst, e * frame, voice, k * frame - u);
      }
    }

    // Scale each track so its loudest sample is 0.5; silent tracks stay
    // silent.
    final result = <Float32List>[];
    for (final t in out) {
      var peak = 0.0;
      for (final sample in t) {
        peak = math.max(peak, sample.abs());
      }
      if (peak <= 0.01) {
        result.add(Float32List(t.length));
      } else {
        final scaled = Float32List(t.length);
        for (var s = 0; s < t.length; s++) {
          scaled[s] = t[s] * 0.5 / peak;
        }
        result.add(scaled);
      }
    }
    return result;
  }

  /// Cuts the quiet ends off [track], keeping 3200 samples (0.2 s) of pad
  /// around the loud part. Only whole 480-sample blocks are considered; a
  /// block counts as loud when its rms is above a tenth of the loudest
  /// block's rms. Returns the whole track when no block is loud.
  static PersonTrack trim(Float32List track) {
    const block = 480;
    const pad = 3200;
    final n = track.length;
    final nb = n ~/ block;
    final rms = List<double>.filled(nb, 0);
    var maxRms = 0.0;
    for (var b = 0; b < nb; b++) {
      var e = 0.0;
      for (var t = b * block; t < (b + 1) * block; t++) {
        e += track[t] * track[t];
      }
      rms[b] = math.sqrt(e / block);
      maxRms = math.max(maxRms, rms[b]);
    }
    var first = -1;
    var last = -1;
    for (var b = 0; b < nb; b++) {
      if (rms[b] > 0.1 * maxRms) {
        if (first < 0) first = b;
        last = b;
      }
    }
    if (first < 0) return PersonTrack(track, 0);
    final start = math.max(0, first * block - pad);
    final end = math.min(n, (last + 1) * block + pad);
    return PersonTrack(Float32List.sublistView(track, start, end), start);
  }

  /// Per-frame speech probabilities for the three people, as booleans.
  ///
  /// Walks the clip with overlapping [window]-sample windows. Each window's
  /// rows are aligned with the rows already seen (when the windows overlap)
  /// by trying every assignment of new rows to old rows and keeping the one
  /// that agrees best with the running averages.
  Future<List<List<bool>>> _who(Float32List x, int nf) async {
    final sums = List.generate(3, (_) => List<double>.filled(nf, 0));
    final seen = List<int>.filled(nf, 0);
    var k = 0;
    while (true) {
      final w = Float32List(window);
      final take = math.min(window, x.length - k);
      if (take > 0) w.setRange(0, take, x, k);
      final y = await whoTalks(w);
      await Future<void>.delayed(Duration.zero);

      final frames = y.length ~/ 7;
      // Probability that each person talks in each frame: the sum of the
      // class probabilities of the classes that contain that person.
      final prob = List.generate(3, (_) => List<double>.filled(frames, 0));
      for (var i = 0; i < frames; i++) {
        for (var s = 0; s < 3; s++) {
          var sum = 0.0;
          for (var c = 0; c < 7; c++) {
            if (_classes[c].contains(s)) sum += math.exp(y[i * 7 + c]);
          }
          prob[s][i] = sum;
        }
      }

      final f = k ~/ frame;
      final l = math.min(frames, nf - f);
      if (l <= 0) break;

      var rows = prob;
      if (k > 0) {
        // Overlap: pick the assignment of the new window's rows to the old
        // rows that agrees best with the running averages over the frames
        // both windows cover. Ties go to the first assignment in
        // lexicographic order.
        var best = -1.0;
        var q = const [0, 1, 2];
        for (final p in const [
          [0, 1, 2],
          [0, 2, 1],
          [1, 0, 2],
          [1, 2, 0],
          [2, 0, 1],
          [2, 1, 0],
        ]) {
          var score = 0.0;
          for (var r = 0; r < 3; r++) {
            for (var i = 0; i < l; i++) {
              if (seen[f + i] > 0) {
                score += (sums[r][f + i] / seen[f + i]) * rows[p[r]][i];
              }
            }
          }
          if (score > best) {
            best = score;
            q = p;
          }
        }
        rows = [rows[q[0]], rows[q[1]], rows[q[2]]];
      }

      for (var i = 0; i < l; i++) {
        for (var r = 0; r < 3; r++) {
          sums[r][f + i] += rows[r][i];
        }
        seen[f + i] += 1;
      }

      if (k + window >= x.length) break;
      k += step;
    }
    return List.generate(
        3,
        (r) => List.generate(
            nf, (i) => sums[r][i] / math.max(seen[i], 1) > 0.5));
  }

  /// Fills gaps shorter than [g] frames, then drops blips shorter than [g]
  /// frames. Only gaps and blips away from the ends of the row are touched.
  List<bool> _tidy(List<bool> b, int g) {
    final out = List<bool>.of(b);
    for (final v in const [true, false]) {
      var i = 0;
      while (i < out.length) {
        var j = i;
        while (j < out.length && out[j] == out[i]) {
          j++;
        }
        if (out[i] != v && j - i < g && i > 0 && j < out.length) {
          for (var t = i; t < j; t++) {
            out[t] = v;
          }
        }
        i = j;
      }
    }
    return out;
  }
}