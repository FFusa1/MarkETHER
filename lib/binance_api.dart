/// Read-only access to Binance public market data. No API key, no trading.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'analyzer.dart';
import 'models.dart';
import 'scalp_analyzer.dart';
import 'learning.dart';
import 'trend_strategy.dart';

class BinanceApi {
  /// The second host is Binance's official public market-data mirror,
  /// used automatically if the main API is unreachable.
  static const _hosts = ['https://api.binance.com', 'https://data-api.binance.vision'];
  int _hostIndex = 0;
  final http.Client _client = http.Client();

  Future<dynamic> _get(String path, [Map<String, String>? query]) async {
    Object? lastError;
    for (var attempt = 0; attempt < _hosts.length; attempt++) {
      final idx = (_hostIndex + attempt) % _hosts.length;
      final uri = Uri.parse('${_hosts[idx]}$path').replace(queryParameters: query);
      try {
        final res = await _client.get(uri).timeout(const Duration(seconds: 20));
        if (res.statusCode == 200) {
          _hostIndex = idx;
          return jsonDecode(res.body);
        }
        lastError = 'HTTP ${res.statusCode}';
      } catch (e) {
        lastError = e;
      }
    }
    throw Exception('Could not reach Binance ($lastError). Check your internet connection.');
  }

  Future<List<Ticker>> tickers24h() async {
    final data = await _get('/api/v3/ticker/24hr') as List<dynamic>;
    return data.map((e) => Ticker.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<List<Candle>> klines(String symbol, String interval, {int limit = 250}) async {
    final data = await _get('/api/v3/klines', {
      'symbol': symbol,
      'interval': interval,
      'limit': '$limit',
    }) as List<dynamic>;
    return data.map((e) => Candle.fromJson(e as List<dynamic>)).toList();
  }

  /// Candles between [start] and [end] (max 1000), used to replay what
  /// happened to open paper trades while the app was closed.
  Future<List<Candle>> klinesRange(
      String symbol, String interval, DateTime start, DateTime end) async {
    final data = await _get('/api/v3/klines', {
      'symbol': symbol,
      'interval': interval,
      'startTime': '${start.millisecondsSinceEpoch}',
      'endTime': '${end.millisecondsSinceEpoch}',
      'limit': '1000',
    }) as List<dynamic>;
    return data.map((e) => Candle.fromJson(e as List<dynamic>)).toList();
  }

  /// Current best bid (the price you could sell at right now) per symbol.
  Future<Map<String, double>> bids(List<String> symbols) async {
    if (symbols.isEmpty) return {};
    final data = await _get('/api/v3/ticker/bookTicker', {'symbols': jsonEncode(symbols)})
        as List<dynamic>;
    return {
      for (final e in data.cast<Map<String, dynamic>>())
        e['symbol'] as String: double.parse(e['bidPrice'] as String),
    };
  }

  /// Current best ask (the price you would buy at right now) per symbol.
  Future<Map<String, double>> asks(List<String> symbols) async {
    if (symbols.isEmpty) return {};
    final data = await _get('/api/v3/ticker/bookTicker', {'symbols': jsonEncode(symbols)})
        as List<dynamic>;
    return {
      for (final e in data.cast<Map<String, dynamic>>())
        e['symbol'] as String: double.parse(e['askPrice'] as String),
    };
  }

  Future<OrderBook> depth(String symbol, {int limit = 50}) async {
    final data = await _get('/api/v3/depth', {'symbol': symbol, 'limit': '$limit'});
    return OrderBook.fromJson(data as Map<String, dynamic>);
  }
}

/// Stablecoins, fiat, wrapped and pegged assets — not worth "analysing".
const _excludedBases = {
  'USDC', 'FDUSD', 'TUSD', 'BUSD', 'DAI', 'USDP', 'USDE', 'PYUSD', 'USD1', 'XUSD',
  'BFUSD', 'RLUSD', 'USDS', 'EUR', 'EURI', 'AEUR', 'GBP', 'TRY', 'BRL', 'PAXG',
  'XAUT', 'WBTC', 'WBETH', 'BETH', 'BNSOL', 'UST', 'USTC', 'SUSD', 'U', 'USDD',
  'FRAX', 'LUSD', 'GUSD', 'USDT',
};
// Any other stablecoin is caught by Ticker.looksPegged / isPegged().

/// The [topN] most-traded USDT pairs (no stablecoins / wrapped / leveraged
/// tokens), always including BTC.
List<Ticker> _universe(List<Ticker> tickers, int topN, double minQuoteVolume) {
  final universe = tickers.where((t) {
    if (!t.symbol.endsWith('USDT')) return false;
    final base = t.symbol.substring(0, t.symbol.length - 4);
    if (base.isEmpty || _excludedBases.contains(base)) return false;
    if (base.endsWith('DOWN') || base.endsWith('BULL') || base.endsWith('BEAR')) return false;
    if (t.looksPegged) return false;
    return t.quoteVolume >= minQuoteVolume && t.trades > 0 && t.lastPrice > 0;
  }).toList()
    ..sort((a, b) => b.quoteVolume.compareTo(a.quoteVolume));
  final selected = universe.take(topN).toList();
  if (!selected.any((t) => t.symbol == 'BTCUSDT')) {
    final btc = tickers.where((t) => t.symbol == 'BTCUSDT');
    if (btc.isNotEmpty) selected.insert(0, btc.first);
  }
  return selected;
}

/// Runs [task] over [items] with 6 parallel workers (well under Binance limits).
Future<int> _pool<T>(List<T> items, Future<void> Function(T) task) async {
  var next = 0, failed = 0;
  Future<void> worker() async {
    while (next < items.length) {
      final t = items[next++];
      try {
        await task(t);
      } catch (_) {
        failed++;
      }
    }
  }

  await Future.wait(List.generate(6, (_) => worker()));
  return failed;
}

class MarketScanner {
  final BinanceApi api;
  MarketScanner([BinanceApi? api]) : api = api ?? BinanceApi();

  /// Picks the [topN] most-traded USDT pairs, downloads their candles
  /// (1d + 4h for swing, 5m + 15m + order book for scalp) and scores each.
  Future<ScanResult> scan({
    TradeMode mode = TradeMode.swing,
    int topN = 50,
    double minQuoteVolume = 5e6,
    void Function(int done, int total)? onProgress,
  }) async {
    final tickers = await api.tickers24h();
    final selected = _universe(tickers, topN, minQuoteVolume);

    // Market regime from BTC, on the timeframe that matters for this mode.
    final List<Candle> btcCandles;
    final MarketRegime regime;
    if (mode == TradeMode.swing) {
      btcCandles = await api.klines('BTCUSDT', '1d', limit: 250);
      regime = analyzeRegime(btcCandles);
    } else {
      btcCandles = await api.klines('BTCUSDT', '15m', limit: 100);
      regime = analyzeScalpRegime(btcCandles);
    }

    Future<CoinAnalysis?> analyzeOne(Ticker t) async {
      if (mode == TradeMode.swing) {
        final daily = t.symbol == 'BTCUSDT'
            ? btcCandles
            : await api.klines(t.symbol, '1d', limit: 250);
        final h4 = await api.klines(t.symbol, '4h', limit: 200);
        return analyzeCoin(ticker: t, daily: daily, h4: h4, btcDaily: btcCandles, regime: regime);
      }
      final results = await Future.wait([
        api.klines(t.symbol, '5m', limit: 200),
        t.symbol == 'BTCUSDT' ? Future.value(btcCandles) : api.klines(t.symbol, '15m', limit: 100),
        api.depth(t.symbol),
      ]);
      return analyzeScalp(
        ticker: t,
        m5: results[0] as List<Candle>,
        m15: results[1] as List<Candle>,
        book: results[2] as OrderBook,
        regime: regime,
      );
    }

    final coins = <CoinAnalysis>[];
    var done = 0;
    var failed = 0;
    final total = selected.length;
    onProgress?.call(0, total);

    // Small worker pool keeps us well under Binance rate limits.
    var next = 0;
    Future<void> worker() async {
      while (next < selected.length) {
        final t = selected[next++];
        try {
          final a = await analyzeOne(t);
          if (a != null) coins.add(a);
        } catch (_) {
          failed++;
        }
        done++;
        onProgress?.call(done, total);
      }
    }

    await Future.wait(List.generate(6, (_) => worker()));
    coins.sort((a, b) => b.score.compareTo(a.score));
    return ScanResult(mode, coins, regime, DateTime.now(), failed);
  }

  /// Trend strategy scan: BTC's 1h trend first; only if BTC is in an uptrend,
  /// look for fresh 4h breakouts among the [topN] coins.
  Future<TrendScan> scanTrend({int topN = 50, double minQuoteVolume = 5e6}) async {
    final now = DateTime.now();
    final btcUp = btcUptrend(await api.klines('BTCUSDT', '1h', limit: 260), now);
    if (!btcUp) return TrendScan(false, const [], 0, 0, now);
    final selected = _universe(await api.tickers24h(), topN, minQuoteVolume);
    final signals = <TrendSignal>[];
    final failed = await _pool<Ticker>(selected, (t) async {
      final s = analyzeTrend(ticker: t, h4: await api.klines(t.symbol, '4h', limit: 260), now: now);
      if (s != null && s.freshAt(now)) signals.add(s);
    });
    signals.sort((a, b) => b.volumeRatio.compareTo(a.volumeRatio));
    return TrendScan(true, signals, selected.length, failed, now);
  }

  /// Learning mode: every setup on every coin, plus a market snapshot.
  Future<LearnScan> scanLearn({int topN = 50, double minQuoteVolume = 5e6}) async {
    final now = DateTime.now();
    final btc = BtcContext.of(closedCandles(
        await api.klines('BTCUSDT', '1h', limit: 260), const Duration(hours: 1), now));
    if (btc == null) return LearnScan(null, const [], 0, 0, now);
    final selected = _universe(await api.tickers24h(), topN, minQuoteVolume);
    final signals = <LearnSignal>[];
    final failed = await _pool<Ticker>(selected, (t) async {
      final h1 = await api.klines(t.symbol, '1h', limit: 260);
      final h4 = await api.klines(t.symbol, '4h', limit: 260);
      signals.addAll(learnSignals(ticker: t, h1Raw: h1, h4Raw: h4, btc: btc, now: now));
    });
    return LearnScan(btc, signals, selected.length, failed, now);
  }
}
