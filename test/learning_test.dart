import 'package:flutter_test/flutter_test.dart';
import 'package:market_ai/bot/paper_bot.dart';
import 'package:market_ai/learning.dart';
import 'package:market_ai/models.dart';

final t0 = DateTime(2025, 1, 1);

List<Candle> rising(int n, Duration interval, {double step = 0.1}) => [
      for (var i = 0; i < n; i++)
        Candle(
          openTime: t0.add(interval * i),
          open: 100 + (i - 1) * step,
          high: 100 + i * step + 0.2,
          low: 100 + i * step - 0.2,
          close: 100 + i * step,
          volume: 1,
          quoteVolume: 100,
        ),
    ];

/// Feature vector where only "BTC in uptrend" (index 0) and one setup vary.
List<double> f({required bool btcUp, String setup = 'pullback1h'}) => [
      btcUp ? 1.0 : 0.0,
      for (var j = 1; j < 12; j++) 0.0,
      for (final s in learnSetups) s == setup ? 1.0 : 0.0,
    ];

Trade trade(int i, {required bool win, required List<double> snap, String learn = 'learning'}) => Trade(
      symbol: 'AUSDT',
      base: 'A',
      entryTime: t0.add(Duration(hours: i)),
      exitTime: t0.add(Duration(hours: i + 1)),
      entryPrice: 100,
      exitPrice: win ? 103 : 98,
      qty: 0.1,
      reason: 'test',
      score: 0,
      features: const {},
      entry: 'Pullback 1h',
      snapshot: snap,
      learn: learn,
      chance: learn == 'learning' ? -1 : 0.6,
    );

void main() {
  test('feature vector matches the feature names', () {
    const h1 = Duration(hours: 1);
    final c = rising(260, h1);
    final btc = BtcContext.of(c)!;
    expect(btc.up, isTrue);
    final v = featuresAt(c, btc, 'trend4h', t0.add(h1 * 260))!;
    expect(v.length, featureNames.length);
    expect(v.last, 1.0); // trend4h is the last setup
    expect(featuresAt(c.sublist(0, 100), btc, 'trend4h', t0), isNull);
  });

  group('model', () {
    // Wins when BTC is up (80%), loses when it is down (80%).
    final x = <List<double>>[];
    final y = <double>[];
    for (var i = 0; i < 200; i++) {
      final up = i.isEven;
      final win = up ? i % 10 != 0 : i % 10 == 1;
      x.add(f(btcUp: up));
      y.add(win ? 2.5 : -1.0);
    }
    final m = TradeModel.train(x, y);

    test('learns when trades win and when they lose', () {
      expect(m.winChance(f(btcUp: true)), greaterThan(0.6));
      expect(m.winChance(f(btcUp: false)), lessThan(0.4));
      expect(m.approves(f(btcUp: true)), isTrue);
      expect(m.approves(f(btcUp: false)), isFalse);
      expect(m.lessons().first, 'Wins more when BTC is in an uptrend');
    });

    test('decides: learning, approved, explore or skip', () {
      expect(learnDecision(null, f(btcUp: false), 0.9), 'learning');
      expect(learnDecision(m, f(btcUp: true), 0.9), 'approved');
      expect(learnDecision(m, f(btcUp: false), 0.1), 'explore');
      expect(learnDecision(m, f(btcUp: false), 0.9), isNull);
    });
  });

  test('model needs enough closed trades, then trains on them', () {
    final few = [for (var i = 0; i < learnMinTrades - 1; i++) trade(i, win: i.isEven, snap: f(btcUp: i.isEven))];
    expect(trainModel(few), isNull);
    final enough = [
      for (var i = 0; i < learnMinTrades + 50; i++) trade(i, win: i.isEven, snap: f(btcUp: i.isEven)),
      // trades without a snapshot (other strategies) are ignored
      trade(999, win: true, snap: const []),
    ];
    final m = trainModel(enough)!;
    expect(m.trainedOn, learnMinTrades + 50);
    expect(m.approves(f(btcUp: true)), isTrue);
  });

  test('results split by what the model said', () {
    final by = statsByLearn([
      trade(1, win: true, snap: f(btcUp: true), learn: 'approved'),
      trade(2, win: false, snap: f(btcUp: true), learn: 'approved'),
      trade(3, win: false, snap: f(btcUp: false), learn: 'explore'),
      trade(4, win: true, snap: f(btcUp: false)),
    ]);
    expect(by.keys.toList(), ['learning', 'approved', 'explore']);
    expect(by['approved']!.trades, 2);
    expect(by['explore']!.wins, 0);
  });

  test('snapshot survives save/load; learning settings', () {
    final t = trade(1, win: true, snap: f(btcUp: true), learn: 'approved');
    final back = Trade.fromJson(t.toJson());
    expect(back.snapshot, t.snapshot);
    expect(back.learn, 'approved');
    expect(back.chance, 0.6);
    final p = Position(
      symbol: 'AUSDT',
      base: 'A',
      entryTime: t0,
      entryPrice: 100,
      qty: 0.1,
      stop: 98,
      target: 103,
      score: 60,
      features: const {},
      lastChecked: t0,
      snapshot: f(btcUp: false),
      learn: 'explore',
      chance: 0.3,
    );
    final pb = Position.fromJson(p.toJson());
    expect(pb.snapshot, p.snapshot);
    expect(pb.learn, 'explore');
    final s = BotSettings.fromJson(BotSettings(strategy: 'learn').toJson());
    expect(s.strategy, 'learn');
    expect(maxOpenOf(s), learnMaxOpen);
    expect(maxOpenOf(BotSettings()), 3);
  });
}
