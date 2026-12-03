import 'package:flutter_test/flutter_test.dart';
import 'package:market_ai/bot/paper_bot.dart';
import 'package:market_ai/models.dart';
import 'package:market_ai/trend_strategy.dart';

final t0 = DateTime(2025, 1, 1);
const ticker = Ticker(
    symbol: 'AUSDT', lastPrice: 1, changePercent: 0, quoteVolume: 1e8, high: 1, low: 1, trades: 1);

/// Steadily rising candles of [interval]; the last one can break out.
List<Candle> rising(int n, Duration interval,
    {double step = 0.1, double? lastClose, double lastVolume = 100}) {
  final out = <Candle>[];
  var prev = 100.0;
  for (var i = 0; i < n; i++) {
    final close = i == n - 1 && lastClose != null ? lastClose : 100 + i * step;
    out.add(Candle(
      openTime: t0.add(interval * i),
      open: prev,
      high: close + 0.2,
      low: close - 0.2,
      close: close,
      volume: 1,
      quoteVolume: i == n - 1 ? lastVolume : 100,
    ));
    prev = close;
  }
  return out;
}

Position trendPos() => Position(
      symbol: 'AUSDT',
      base: 'A',
      entryTime: t0,
      entryPrice: 100,
      qty: 0.1,
      stop: 96,
      target: 0,
      score: 0,
      features: const {},
      entry: 'Trend',
      lastChecked: t0,
      trail: 6,
      maxHoldMin: trendMaxHold.inMinutes,
    );

Candle m(int minute, {required double high, required double low}) => Candle(
      openTime: t0.add(Duration(minutes: minute)),
      open: (high + low) / 2,
      high: high,
      low: low,
      close: (high + low) / 2,
      volume: 1,
      quoteVolume: 100,
    );

void main() {
  const h4 = Duration(hours: 4);
  final afterLast = t0.add(h4 * 240); // the 240th candle has just closed

  group('4h breakout signal', () {
    test('new 30-candle high on 4x volume above the EMA200 is a signal', () {
      final s = analyzeTrend(
          ticker: ticker, h4: rising(240, h4, lastClose: 126, lastVolume: 400), now: afterLast);
      expect(s, isNotNull);
      expect(s!.volumeRatio, closeTo(4, 1e-9));
      expect(s.close, 126);
      expect(s.freshAt(afterLast), isTrue);
      expect(s.freshAt(afterLast.add(const Duration(hours: 5))), isFalse);
      expect(s.stopDistance, closeTo(2 * s.atr, 1e-9));
    });

    test('no signal without the volume', () {
      expect(analyzeTrend(ticker: ticker, h4: rising(240, h4, lastClose: 126), now: afterLast), isNull);
    });

    test('ignores the candle that is still forming', () {
      final stillOpen = t0.add(h4 * 239).add(const Duration(hours: 1));
      expect(
          analyzeTrend(
              ticker: ticker, h4: rising(240, h4, lastClose: 126, lastVolume: 400), now: stillOpen),
          isNull);
    });

    test('BTC uptrend filter', () {
      const h1 = Duration(hours: 1);
      final now = t0.add(h1 * 300);
      expect(btcUptrend(rising(300, h1), now), isTrue);
      expect(btcUptrend(rising(300, h1, step: -0.1), now), isFalse);
    });
  });

  group('trailing stop', () {
    const hour = Duration(minutes: 60);

    test('stop follows the price up and sells when the trend breaks', () {
      final p = trendPos();
      expect(exitOnPrice(p, 110, t0.add(hour), hour), isNull); // no target, no 60 min limit
      expect(p.stop, 104);
      expect(exitOnPrice(p, 105, t0.add(hour), hour), isNull);
      expect(p.stop, 104); // never moves down
      final e = exitOnPrice(p, 103.9, t0.add(hour), hour)!;
      expect(e.reason, 'Trailing stop');
      expect(e.price, 103.9);
    });

    test('works while the app was closed too', () {
      final p = trendPos();
      final e = replayExit(p, [m(1, high: 110, low: 101), m(2, high: 106, low: 103.5)],
          t0.add(trendMaxHold))!;
      expect(e.reason, 'Trailing stop (app closed)');
      expect(e.price, 104);
    });

    test('survives save/load', () {
      final p = trendPos()..highest = 120;
      final back = Position.fromJson(p.toJson());
      expect(back.trail, 6);
      expect(back.highest, 120);
      expect(back.target, 0);
      expect(back.maxHoldMin, trendMaxHold.inMinutes);
    });
  });

  test('trend is the default strategy and results are grouped by entry', () {
    expect(BotSettings().strategy, 'trend');
    expect(BotSettings.fromJson(const {}).strategy, 'trend');
    expect(BotSettings.fromJson(BotSettings(strategy: 'scalp').toJson()).strategy, 'scalp');
    Trade t(String entry, double exit) => Trade(
          symbol: 'AUSDT',
          base: 'A',
          entryTime: t0,
          exitTime: t0.add(const Duration(hours: 9)),
          entryPrice: 100,
          exitPrice: exit,
          qty: 0.1,
          reason: 'test',
          score: entry == 'Trend' ? 0 : 75,
          features: const {},
          entry: entry,
        );
    final by = statsByEntry([t('Trend', 110), t('Trend', 97), t('LONG NOW', 99)]);
    expect(by.keys.toList(), ['Trend', 'LONG NOW']);
    expect(by['Trend']!.trades, 2);
    expect(by['Trend']!.wins, 1);
  });
}
