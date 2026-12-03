/// Trend strategy: 4-hour breakout with a trailing stop.
///
/// The only strategy that made money in our backtest (6 months, 30 coins,
/// 0.2% fees + slippage): about +1.1% per trade on average, 35% winners,
/// a few big wins paying for many small losses. Scalping and dip-buying
/// strategies, including the app's original scalp mode, lost money.
///
/// Rules (on CLOSED 4h candles):
///   buy  when the close breaks above the highest high of the previous 30
///        candles (5 days), on at least 1.5x the average volume of the
///        previous 20 candles, above the 200-candle EMA, and only while BTC
///        is in an uptrend on the 1h chart (close > EMA200 and EMA50 > EMA200)
///   stop 2x ATR below entry, then trail 3x ATR below the highest price seen
///   no fixed target; give up after 28 days
library;

import 'dart:math' as math;

import 'indicators.dart';
import 'models.dart';
import 'patterns.dart';

const trendLookback = 30;
const trendVolumeRatio = 1.5;
const trendStopAtr = 2.0;
const trendTrailAtr = 3.0;
const trendMaxHold = Duration(days: 28);
const _h4 = Duration(hours: 4);

/// Candles whose period has fully ended at [now] (Binance also sends the
/// one still forming).
List<Candle> closedCandles(List<Candle> c, Duration interval, DateTime now) =>
    c.where((k) => !k.openTime.add(interval).isAfter(now)).toList();

/// BTC uptrend on the 1h chart: last closed close above EMA200 and EMA50 above EMA200.
bool btcUptrend(List<Candle> btc1h, DateTime now) {
  final c = closedCandles(btc1h, const Duration(hours: 1), now);
  final closes = c.map((k) => k.close).toList();
  final e50 = lastOf(ema(closes, 50));
  final e200 = lastOf(ema(closes, 200));
  if (e50 == null || e200 == null) return false;
  return closes.last > e200 && e50 > e200;
}

class TrendSignal {
  final Ticker ticker;
  final String symbol;
  final String base;

  /// Close of the breakout candle and the level it broke.
  final double close;
  final double breakoutLevel;
  final double atr;
  final double volumeRatio;
  final DateTime candleClose;
  final List<ChartPattern> patterns;

  const TrendSignal({
    required this.ticker,
    required this.symbol,
    required this.base,
    required this.close,
    required this.breakoutLevel,
    required this.atr,
    required this.volumeRatio,
    required this.candleClose,
    this.patterns = const [],
  });

  double get stopDistance => trendStopAtr * atr;
  double get trailDistance => trendTrailAtr * atr;

  /// Highest price still worth paying: half an ATR above the breakout close.
  double get maxEntry => close + 0.5 * atr;

  /// Breakout is still fresh: we are within the 4h candle after it.
  bool freshAt(DateTime now) => now.isBefore(candleClose.add(_h4));
}

/// Breakout on the last closed 4h candle, or null. BTC's trend is checked
/// separately (once per scan) with [btcUptrend].
TrendSignal? analyzeTrend({required Ticker ticker, required List<Candle> h4, required DateTime now}) {
  final c = closedCandles(h4, _h4, now);
  if (c.length < 210) return null;
  final i = c.length - 1;
  final closes = c.map((k) => k.close).toList();
  final e200 = ema(closes, 200)[i];
  final a = atr(c)[i];
  if (e200 == null || a == null || a <= 0) return null;
  var prevHigh = 0.0;
  for (var j = i - trendLookback; j < i; j++) {
    prevHigh = math.max(prevHigh, c[j].high);
  }
  var vol = 0.0;
  for (var j = i - 20; j < i; j++) {
    vol += c[j].quoteVolume;
  }
  final volRatio = vol > 0 ? c[i].quoteVolume / (vol / 20) : 0.0;
  if (closes[i] <= prevHigh || closes[i] <= e200 || volRatio < trendVolumeRatio) return null;
  final symbol = ticker.symbol;
  return TrendSignal(
    ticker: ticker,
    symbol: symbol,
    base: symbol.endsWith('USDT') ? symbol.substring(0, symbol.length - 4) : symbol,
    close: closes[i],
    breakoutLevel: prevHigh,
    atr: a,
    volumeRatio: volRatio,
    candleClose: c[i].openTime.add(_h4),
    patterns: detectPatterns(chart: c, chartLabel: '4h', candles: c, candleLabel: '4h'),
  );
}

class TrendScan {
  final bool btcUp;
  final List<TrendSignal> signals;
  final int scanned;
  final int failed;
  final DateTime time;
  const TrendScan(this.btcUp, this.signals, this.scanned, this.failed, this.time);
}
