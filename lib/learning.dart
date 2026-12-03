/// Learning mode: several trade setups (bounces, breakouts, pullbacks) for
/// every market, a snapshot of the market at each entry, and a small model
/// trained on the bot's own closed trades that learns which conditions win.
///
/// Backtest (walk-forward, no peeking): the setups alone lost about -0.24% per
/// trade; filtered by the learned model, results improved to about break-even
/// overall and turned positive in the BTC-down months, but only after enough
/// trades to learn from. Learning picks better trades among the candidates;
/// it cannot create an edge that none of them has. That is why the app shows
/// approved vs rejected results side by side.
library;

import 'dart:math' as math;

import 'indicators.dart';
import 'models.dart';
import 'trend_strategy.dart';

const learnSetups = ['breakout1h', 'capitulation1h', 'oversold4h', 'pullback1h', 'trend4h'];

const setupNames = {
  'breakout1h': 'Breakout 1h',
  'capitulation1h': 'Crash bounce 1h',
  'oversold4h': 'Oversold bounce 4h',
  'pullback1h': 'Pullback 1h',
  'trend4h': 'Trend 4h',
};

/// Closed learning trades needed before the model starts approving trades.
const learnMinTrades = 150;

const featureNames = [
  'BTC in uptrend',
  'BTC 24h change',
  'BTC vs its 1h EMA20',
  'RSI',
  'Price vs EMA20',
  'Price vs EMA200',
  'Volatility (ATR)',
  'Coin 24h change',
  'Coin vs BTC (24h)',
  'Volume surge',
  'Hour (sin)',
  'Hour (cos)',
  ...learnSetups,
];

class LearnSignal {
  final Ticker ticker;
  final String symbol;
  final String base;
  final String setup;

  /// Stop / target / trailing distance as a fraction of the entry price (0 = none).
  final double stopFrac;
  final double targetFrac;
  final double trailFrac;
  final Duration maxHold;

  /// Highest price worth paying (close + half an ATR).
  final double maxEntry;
  final DateTime candleClose;
  final Duration interval;

  /// Market snapshot at entry, same order as [featureNames].
  final List<double> features;

  const LearnSignal({
    required this.ticker,
    required this.symbol,
    required this.base,
    required this.setup,
    required this.stopFrac,
    required this.targetFrac,
    required this.trailFrac,
    required this.maxHold,
    required this.maxEntry,
    required this.candleClose,
    required this.interval,
    required this.features,
  });

  bool freshAt(DateTime now) => now.isBefore(candleClose.add(interval));
  String get key => '$symbol|$setup|${candleClose.millisecondsSinceEpoch}';
}

// ---------------------------------------------------------------------------
// features
// ---------------------------------------------------------------------------

/// BTC context shared by every coin in a scan.
class BtcContext {
  final bool up;
  final double ret24;
  final double vsEma20;
  const BtcContext(this.up, this.ret24, this.vsEma20);

  static BtcContext? of(List<Candle> btc1hClosed) {
    final c = btc1hClosed;
    if (c.length < 210) return null;
    final cl = c.map((k) => k.close).toList();
    final e20 = lastOf(ema(cl, 20))!;
    final e50 = lastOf(ema(cl, 50))!;
    final e200 = lastOf(ema(cl, 200))!;
    final p = cl.last;
    return BtcContext(p > e200 && e50 > e200, (p / cl[cl.length - 25] - 1) * 100, (p / e20 - 1) * 100);
  }
}

/// Snapshot of a coin's 1h chart (closed candles) and BTC, plus the setup.
List<double>? featuresAt(List<Candle> h1, BtcContext btc, String setup, DateTime entryTime) {
  final n = h1.length;
  if (n < 210) return null;
  final cl = h1.map((k) => k.close).toList();
  final k = n - 1;
  final r = rsi(cl, 14)[k], e20 = ema(cl, 20)[k], e200 = ema(cl, 200)[k], a = atr(h1)[k];
  if (r == null || e20 == null || e200 == null || a == null) return null;
  final p = cl[k];
  var recent = 0.0, prior = 0.0;
  for (var j = k - 2; j <= k; j++) {
    recent += h1[j].quoteVolume;
  }
  for (var j = k - 26; j < k - 2; j++) {
    prior += h1[j].quoteVolume;
  }
  final volr = prior > 0 ? (recent / 3) / (prior / 24) : 1.0;
  final ret24 = (p / cl[k - 24] - 1) * 100;
  final hour = entryTime.toUtc().hour;
  return [
    btc.up ? 1.0 : 0.0,
    btc.ret24 / 3,
    btc.vsEma20,
    (r - 50) / 15,
    (p / e20 - 1) * 100 / 2,
    (p / e200 - 1) * 100 / 10,
    a / p * 100,
    ret24 / 5,
    (ret24 - btc.ret24) / 5,
    math.log(math.max(volr, 1e-3)),
    math.sin(2 * math.pi * hour / 24),
    math.cos(2 * math.pi * hour / 24),
    for (final s in learnSetups) s == setup ? 1.0 : 0.0,
  ];
}

// ---------------------------------------------------------------------------
// setups (signal on the last CLOSED candle)
// ---------------------------------------------------------------------------

typedef _Setup = ({String setup, double stopFrac, double targetFrac, double trailFrac, Duration maxHold,
    double maxEntry, DateTime candleClose, Duration interval});

/// All setups firing now for one coin. [h1] and [h4] may include the candle
/// still forming; only closed candles are used.
List<LearnSignal> learnSignals({
  required Ticker ticker,
  required List<Candle> h1Raw,
  required List<Candle> h4Raw,
  required BtcContext btc,
  required DateTime now,
}) {
  const hour = Duration(hours: 1), four = Duration(hours: 4);
  final h1 = closedCandles(h1Raw, hour, now);
  final h4 = closedCandles(h4Raw, four, now);
  final found = <_Setup>[];
  if (h1.length >= 210) {
    final i = h1.length - 1;
    final cl = h1.map((k) => k.close).toList();
    final a = atr(h1)[i]!;
    final e20s = ema(cl, 20), e50 = ema(cl, 50)[i]!;
    final e20 = e20s[i]!;
    final close = cl[i];
    final closeAt = h1[i].openTime.add(hour);
    final green = close > h1[i].open;
    double maxHigh(int from, int to) {
      var m = 0.0;
      for (var j = from; j < to; j++) {
        m = math.max(m, h1[j].high);
      }
      return m;
    }

    double avgVol(int from, int to) {
      var s = 0.0;
      for (var j = from; j < to; j++) {
        s += h1[j].quoteVolume;
      }
      return s / (to - from);
    }

    // Breakout 1h: new 24h high on 1.5x volume, trail 3 ATR, max 72h.
    if (close > maxHigh(i - 24, i) && h1[i].quoteVolume > 1.5 * avgVol(i - 20, i)) {
      found.add((setup: 'breakout1h', stopFrac: 2 * a / close, targetFrac: 0, trailFrac: 3 * a / close,
          maxHold: const Duration(hours: 72), maxEntry: close + 0.5 * a, candleClose: closeAt, interval: hour));
    }
    // Crash bounce 1h: fell > 3 ATR in 6h on 2.5x volume, then a green candle; target EMA20.
    var maxQv = 0.0;
    for (var j = i - 3; j <= i; j++) {
      maxQv = math.max(maxQv, h1[j].quoteVolume);
    }
    final drop = maxHigh(i - 6, i) - h1[i].low;
    final tgt = e20 / close - 1;
    if (drop > 3 * a && maxQv > 2.5 * avgVol(i - 24, i - 3) && green && tgt >= 0.006) {
      found.add((setup: 'capitulation1h', stopFrac: (close - h1[i].low) / close + 0.003, targetFrac: tgt,
          trailFrac: 0, maxHold: const Duration(hours: 24), maxEntry: close + 0.25 * a, candleClose: closeAt,
          interval: hour));
    }
    // Pullback 1h: uptrend (EMA20 > EMA50), dips to EMA20 and closes green above it; 2:1 target.
    if (e20 > e50 && h1[i].low <= e20 && e20 < close && green) {
      final st = 1.5 * a / close;
      found.add((setup: 'pullback1h', stopFrac: st, targetFrac: 2 * st, trailFrac: 0,
          maxHold: const Duration(hours: 24), maxEntry: close + 0.25 * a, candleClose: closeAt, interval: hour));
    }
  }
  if (h4.length >= 30) {
    final i = h4.length - 1;
    final cl = h4.map((k) => k.close).toList();
    final r = rsi(cl, 14);
    final a = atr(h4)[i];
    final close = cl[i];
    // Oversold bounce 4h: RSI < 30, then a green candle closing above the previous high.
    if (a != null && r[i - 1] != null && r[i - 2] != null &&
        math.min(r[i - 1]!, r[i - 2]!) < 30 && close > h4[i].open && close > h4[i - 1].high) {
      final st = math.max((close - math.min(h4[i].low, h4[i - 1].low)) / close + 0.002, 0.005);
      found.add((setup: 'oversold4h', stopFrac: st, targetFrac: 1.5 * a / close, trailFrac: 0,
          maxHold: const Duration(hours: 48), maxEntry: close + 0.25 * a,
          candleClose: h4[i].openTime.add(four), interval: four));
    }
  }
  // Trend 4h breakout (no BTC filter here: the model learns when it works).
  final t = analyzeTrend(ticker: ticker, h4: h4Raw, now: now);
  if (t != null) {
    found.add((setup: 'trend4h', stopFrac: t.stopDistance / t.close, targetFrac: 0,
        trailFrac: t.trailDistance / t.close, maxHold: trendMaxHold, maxEntry: t.maxEntry,
        candleClose: t.candleClose, interval: four));
  }
  final base = ticker.symbol.endsWith('USDT')
      ? ticker.symbol.substring(0, ticker.symbol.length - 4)
      : ticker.symbol;
  return [
    for (final s in found)
      if (s.stopFrac > 0 && s.stopFrac < 0.25 && s.candleClose.add(s.interval).isAfter(now))
        if (featuresAt(h1, btc, s.setup, now) case final f?)
          LearnSignal(
            ticker: ticker,
            symbol: ticker.symbol,
            base: base,
            setup: s.setup,
            stopFrac: s.stopFrac,
            targetFrac: s.targetFrac,
            trailFrac: s.trailFrac,
            maxHold: s.maxHold,
            maxEntry: s.maxEntry,
            candleClose: s.candleClose,
            interval: s.interval,
            features: f,
          ),
  ];
}

class LearnScan {
  final BtcContext? btc;
  final List<LearnSignal> signals;
  final int scanned;
  final int failed;
  final DateTime time;
  const LearnScan(this.btc, this.signals, this.scanned, this.failed, this.time);
}

// ---------------------------------------------------------------------------
// the model: logistic regression trained on closed trades
// ---------------------------------------------------------------------------

class TradeModel {
  /// weights[0] is the bias.
  List<double> weights;
  final int trainedOn;
  final double avgWinPct;
  final double avgLossPct;

  TradeModel(this.weights, this.trainedOn, this.avgWinPct, this.avgLossPct);

  /// Trains on (features, net % after fees). Deterministic.
  static TradeModel train(List<List<double>> x, List<double> netPct,
      {int epochs = 60, double lr = 0.05, double l2 = 0.02}) {
    final n = x.isEmpty ? featureNames.length : x.first.length;
    final w = List<double>.filled(n + 1, 0);
    final idx = List<int>.generate(x.length, (i) => i);
    final rnd = math.Random(1);
    for (var e = 0; e < epochs; e++) {
      idx.shuffle(rnd);
      for (final i in idx) {
        final g = _sigmoid(_dot(w, x[i])) - (netPct[i] > 0 ? 1 : 0);
        w[0] -= lr * g;
        for (var j = 0; j < n; j++) {
          w[j + 1] -= lr * (g * x[i][j] + l2 * w[j + 1]);
        }
      }
    }
    final wins = netPct.where((v) => v > 0).toList();
    final losses = netPct.where((v) => v <= 0).toList();
    double avg(List<double> l) => l.isEmpty ? 0 : l.reduce((a, b) => a + b) / l.length;
    return TradeModel(w, x.length, avg(wins), avg(losses));
  }

  /// Chance (0..1) that a trade with these features wins.
  double winChance(List<double> f) => _sigmoid(_dot(weights, f));

  /// Expected result in % after fees.
  double expectedPct(List<double> f) {
    final p = winChance(f);
    return p * avgWinPct + (1 - p) * avgLossPct;
  }

  bool approves(List<double> f) => winChance(f) >= 0.5 && expectedPct(f) > 0;

  /// The strongest learned effects, in plain words.
  List<String> lessons([int top = 4]) {
    final items = [
      for (var j = 0; j < featureNames.length && j + 1 < weights.length; j++)
        if (j != 10 && j != 11) (j, weights[j + 1]),
    ]..sort((a, b) => b.$2.abs().compareTo(a.$2.abs()));
    return [
      for (final (j, w) in items.take(top))
        if (w.abs() >= 0.05)
          j >= 12
              ? '${setupNames[learnSetups[j - 12]]} trades ${w > 0 ? 'win more often' : 'lose more often'}'
              : j == 0
                  ? (w > 0 ? 'Wins more when BTC is in an uptrend' : 'Wins more when BTC is NOT in an uptrend')
                  : '${w > 0 ? 'Higher' : 'Lower'} ${featureNames[j].toLowerCase()} → more wins',
    ];
  }
}

double _dot(List<double> w, List<double> x) {
  var z = w[0];
  for (var j = 0; j < x.length && j + 1 < w.length; j++) {
    z += w[j + 1] * x[j];
  }
  return z;
}

double _sigmoid(double z) => 1 / (1 + math.exp(-z.clamp(-30.0, 30.0)));
