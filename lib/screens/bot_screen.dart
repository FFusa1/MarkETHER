import 'package:flutter/material.dart';

import '../bot/paper_bot.dart';
import '../format.dart';
import '../learning.dart';

class BotScreen extends StatelessWidget {
  final PaperBot bot;
  const BotScreen({super.key, required this.bot});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('MarkETHER Bot', style: TextStyle(fontWeight: FontWeight.bold))),
      body: ListenableBuilder(
        listenable: bot,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.only(bottom: 32),
          children: [
            _StatusCard(bot: bot),
            if (isLearn(bot.settings) || learnTrades(bot.trades).isNotEmpty) _SelfLearnCard(bot: bot),
            const _BacktestCard(),
            _SummaryRow(bot: bot),
            _OpenPositions(bot: bot),
            _StatsCard(bot: bot),
            _TierCard(bot: bot),
            _PatternCard(bot: bot),
            _LearningCard(bot: bot),
            _SettingsCard(bot: bot),
            _Journal(bot: bot),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: OutlinedButton.icon(
                icon: const Icon(Icons.restart_alt),
                label: const Text('Reset paper account'),
                onPressed: () => _confirmReset(context),
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Text(
                'Paper mode uses fake money on real Binance prices: it buys at the ask, sells at the '
                'bid or the target, and pays 0.1% fees on each side. Results are a simulation and '
                'not financial advice.',
                style: TextStyle(color: Colors.white38, fontSize: 11),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmReset(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Reset paper account?'),
        content: const Text(
            'This deletes all paper trades, open positions and learning data. It cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Reset')),
        ],
      ),
    );
    if (ok == true) await bot.resetPaper();
  }
}

class _Section extends StatelessWidget {
  final String title;
  final Widget? trailing;
  final List<Widget> children;
  const _Section({required this.title, this.trailing, required this.children});

  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.bold))),
              if (trailing != null) trailing!,
            ]),
            const SizedBox(height: 10),
            ...children,
          ]),
        ),
      );
}

class _StatusCard extends StatelessWidget {
  final PaperBot bot;
  const _StatusCard({required this.bot});

  @override
  Widget build(BuildContext context) {
    final (color, label) = switch (bot.state) {
      BotState.running => (upColor, bot.busy ? 'SCANNING…' : 'RUNNING'),
      BotState.pausedDailyLimit => (const Color(0xFFFFB300), 'PAUSED · DAILY LOSS LIMIT'),
      BotState.stopped => (Colors.white54, 'STOPPED'),
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(label,
                  style: TextStyle(color: color, fontWeight: FontWeight.bold, fontSize: 12)),
            ),
            const Spacer(),
            if (bot.running)
              FilledButton.tonalIcon(
                icon: const Icon(Icons.stop),
                label: const Text('Stop'),
                onPressed: bot.stop,
              )
            else
              FilledButton.icon(
                icon: const Icon(Icons.play_arrow),
                label: const Text('Start'),
                onPressed: bot.start,
              ),
          ]),
          const SizedBox(height: 12),
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, icon: Icon(Icons.science, size: 18), label: Text('Paper')),
              ButtonSegment(
                  value: true,
                  icon: Icon(Icons.lock, size: 18),
                  label: Text('Live'),
                  enabled: false),
            ],
            selected: const {false},
            onSelectionChanged: (_) {},
          ),
          const SizedBox(height: 6),
          const Text(
            'Live trading unlocks after the paper phase (300+ trades with profit after fees).',
            style: TextStyle(color: Colors.white38, fontSize: 11),
          ),
          const SizedBox(height: 10),
          Text(
            !bot.running
                ? 'Press Start to begin a paper session.'
                : (isLearn(bot.settings)
                        ? 'Learning strategy: every 5 minutes checks the top ${bot.settings.topN} coins '
                            'for 5 setups (bounces after a crash, oversold bounces, pullbacks, '
                            'breakouts), in any market, also while BTC falls. It records the market at '
                            'each entry and learns which conditions win. After $learnMinTrades trades it '
                            'only takes the setups it expects to win (plus a few tests). '
                        : isTrend(bot.settings)
                        ? 'Trend strategy: every 5 minutes checks the top ${bot.settings.topN} coins for '
                            'a 4-hour breakout on strong volume, only while BTC is in an uptrend. '
                            'Holds for hours or days with a trailing stop. '
                        : 'Scalp strategy: scans the top ${bot.settings.topN} coins every minute and buys '
                            '${bot.settings.enterOnLong ? 'LONG and LONG NOW' : 'only LONG NOW'} signals'
                            '${bot.settings.patternTrades ? ', plus bullish chart patterns' : ''}. ') +
                    'Checks open trades every 15 seconds. On Android it keeps running in the '
                    'background (you will see a notification) until you press Stop or swipe the app '
                    'away. In a browser it runs while this tab is open.',
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
          if (bot.running && isTrend(bot.settings) && bot.lastTrend != null) ...[
            const SizedBox(height: 8),
            Text(
              bot.lastTrend!.btcUp
                  ? 'BTC is in an uptrend: looking for breakouts '
                      '(${bot.lastTrend!.signals.length} fresh now).'
                  : 'BTC is not in an uptrend: the bot waits in cash. This is on purpose: in the '
                      'backtest, buying while BTC fell lost money.',
              style: TextStyle(
                  fontSize: 13, color: bot.lastTrend!.btcUp ? upColor : const Color(0xFFFFB300)),
            ),
          ],
          if (bot.lastEvent != null) ...[
            const SizedBox(height: 8),
            Text(bot.lastEvent!, style: const TextStyle(fontSize: 13)),
          ],
          if (bot.lastScan != null)
            Text('Last scan ${timeAgo(bot.lastScan!)}',
                style: const TextStyle(color: Colors.white38, fontSize: 12)),
          if (bot.lastError != null) ...[
            const SizedBox(height: 6),
            Text(bot.lastError!, style: const TextStyle(color: downColor, fontSize: 12)),
          ],
        ]),
      ),
    );
  }
}

String _learnTag(String learn, double chance) => switch (learn) {
      'learning' => 'learning',
      'explore' => 'test ${(chance * 100).round()}%',
      _ => '${(chance * 100).round()}% win chance',
    };

String _held(Duration d) => d.inHours >= 24
    ? '${d.inDays}d ${d.inHours % 24}h'
    : (d.inMinutes >= 60 ? '${d.inHours}h ${d.inMinutes % 60}m' : '${d.inMinutes} min');

String _usd(double v) => '${v >= 0 ? '+' : '−'}\$${v.abs().toStringAsFixed(2)}';

class _SummaryRow extends StatelessWidget {
  final PaperBot bot;
  const _SummaryRow({required this.bot});

  @override
  Widget build(BuildContext context) {
    final s = bot.stats;
    Widget tile(String label, String value, [Color? color]) => Expanded(
          child: Card(
            margin: const EdgeInsets.all(4),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
              child: Column(children: [
                Text(value,
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: color)),
                const SizedBox(height: 2),
                Text(label, style: const TextStyle(color: Colors.white54, fontSize: 11)),
              ]),
            ),
          ),
        );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(children: [
        tile('Today', _usd(bot.todayPnl), changeColor(bot.todayPnl)),
        tile('Total', _usd(s.netUsd), changeColor(s.netUsd)),
        tile('Win rate', s.trades == 0 ? '—' : '${s.winRate.toStringAsFixed(0)}%'),
        tile('Trades', '${s.trades}'),
      ]),
    );
  }
}

class _OpenPositions extends StatelessWidget {
  final PaperBot bot;
  const _OpenPositions({required this.bot});

  @override
  Widget build(BuildContext context) {
    return _Section(
      title: 'Open trades (${bot.open.length}/${maxOpenOf(bot.settings)})',
      trailing: bot.open.isEmpty
          ? null
          : TextButton(onPressed: bot.closeAll, child: const Text('Close all')),
      children: [
        if (bot.open.isEmpty)
          Text(
              isLearn(bot.settings)
                  ? 'No open trades. The bot buys when one of its setups shows up'
                      '${bot.model == null ? '' : ' and the model expects it to win'}.'
                  : isTrend(bot.settings)
                  ? 'No open trades. The bot buys a coin breaking out on the 4-hour chart while '
                      'BTC is in an uptrend.'
                  : 'No open trades. The bot buys when a coin reaches '
                      '${bot.settings.enterOnLong ? 'LONG or LONG NOW' : 'LONG NOW'}.',
              style: const TextStyle(color: Colors.white54)),
        for (final p in bot.open)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(
                      p.learn.isNotEmpty
                          ? '${p.base}  ·  ${p.entry}  ·  ${_learnTag(p.learn, p.chance)}'
                          : p.entry == 'Trend'
                          ? '${p.base}  ·  Trend'
                          : '${p.base}  ·  ${p.entry.isEmpty ? 'score' : p.entry} ${p.score}',
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  if (p.patterns.isNotEmpty)
                    Text(p.patterns.join(', '),
                        style: const TextStyle(color: Color(0xFF80CBC4), fontSize: 12)),
                  Text(
                    'In ${fmtPrice(p.entryPrice)} · '
                    '${p.trail > 0 ? 'trailing stop' : 'stop'} ${fmtPrice(p.stop)}'
                    '${p.target > 0 ? ' · target ${fmtPrice(p.target)}' : ''}\n'
                    '\$${p.size.toStringAsFixed(2)} · ${_held(DateTime.now().difference(p.entryTime))}',
                    style: const TextStyle(color: Colors.white54, fontSize: 12),
                  ),
                ]),
              ),
              Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Text(fmtPrice(p.lastBid ?? p.entryPrice)),
                Text(fmtPct(p.netPctAt(p.lastBid ?? p.entryPrice)),
                    style: TextStyle(
                        color: changeColor(p.netPctAt(p.lastBid ?? p.entryPrice)), fontSize: 12)),
              ]),
              IconButton(
                tooltip: 'Close this trade now',
                icon: const Icon(Icons.close, size: 18),
                onPressed: () => bot.closePosition(p),
              ),
            ]),
          ),
      ],
    );
  }
}

class _StatsCard extends StatelessWidget {
  final PaperBot bot;
  const _StatsCard({required this.bot});

  @override
  Widget build(BuildContext context) {
    final s = bot.stats;
    Widget row(String k, String v, [Color? c]) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(children: [
            Expanded(child: Text(k, style: const TextStyle(color: Colors.white70))),
            Text(v, style: TextStyle(fontWeight: FontWeight.w600, color: c)),
          ]),
        );
    final goal = (s.trades / 300).clamp(0.0, 1.0);
    return _Section(title: 'Paper results', children: [
      row('Trades', '${s.trades}  (${s.wins} wins · ${s.trades - s.wins} losses)'),
      row('Net profit after fees', _usd(s.netUsd), changeColor(s.netUsd)),
      row('Average win', s.wins == 0 ? '—' : fmtPct(s.avgWinPct), upColor),
      row('Average loss', s.trades - s.wins == 0 ? '—' : fmtPct(s.avgLossPct), downColor),
      row('Profit factor',
          s.trades == 0 ? '—' : (s.profitFactor.isInfinite ? '∞' : s.profitFactor.toStringAsFixed(2))),
      row('Worst losing streak', '${s.worstLosingStreak}'),
      const SizedBox(height: 10),
      Text('Progress to the go-live check: ${s.trades} / 300 trades',
          style: const TextStyle(color: Colors.white54, fontSize: 12)),
      const SizedBox(height: 4),
      LinearProgressIndicator(value: goal, minHeight: 6, borderRadius: BorderRadius.circular(3)),
    ]);
  }
}

class _TierCard extends StatelessWidget {
  final PaperBot bot;
  const _TierCard({required this.bot});

  @override
  Widget build(BuildContext context) {
    final byEntry = statsByEntry(bot.trades);
    final tiers = statsByTier(bot.trades);
    final names = byEntry.isEmpty
        ? (isLearn(bot.settings)
            ? setupNames.values.toList()
            : (isTrend(bot.settings) ? const ['Trend'] : const ['LONG NOW', 'LONG', 'Pattern']))
        : byEntry.keys.toList();
    final cols = [for (final n in names) byEntry[n] ?? BotStats.of(const [])];
    Widget cell(String text, {Color? color, bool bold = false, TextAlign align = TextAlign.end}) =>
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Text(text,
              textAlign: align,
              style: TextStyle(
                  color: color ?? (bold ? null : Colors.white70),
                  fontWeight: bold ? FontWeight.bold : FontWeight.normal,
                  fontSize: 13)),
        );
    String pct(double v, bool hasAny) => hasAny ? fmtPct(v) : '—';
    TableRow row(String label, String Function(BotStats) f, [Color? Function(BotStats)? c]) =>
        TableRow(children: [
          cell(label, align: TextAlign.start),
          for (final s in cols) cell(f(s), color: c?.call(s)),
        ]);
    String verdict() {
      const need = 50;
      final a = tiers.longNow, b = tiers.long;
      if (a.trades < need || b.trades < need) {
        return 'Needs at least $need trades in each column to compare fairly '
            '(now ${a.trades} LONG NOW · ${b.trades} LONG). '
            'Use live only the level that ends with profit after fees.';
      }
      final aOk = a.netUsd > 0, bOk = b.netUsd > 0;
      final pat = tiers.pattern;
      final patNote = pat.trades < need
          ? ''
          : (pat.netUsd > 0
              ? ' Pattern buys are profitable too.'
              : ' Pattern buys lose: turn off "Buy on chart patterns" before going live.');
      if (aOk && bOk) {
        return 'Both levels are profitable on paper: "LONG and above" is OK for live.$patNote';
      }
      if (aOk) {
        return 'Only LONG NOW is profitable: set "Enter on" to LONG NOW only before going live.$patNote';
      }
      if (bOk) {
        return 'Only LONG is profitable so far, which is unusual: keep collecting paper data.$patNote';
      }
      return 'Neither level is profitable yet: do not go live, keep paper trading.$patNote';
    }

    return _Section(title: 'Results by entry signal', children: [
      Table(
        columnWidths: {
          0: const FlexColumnWidth(1.25),
          for (var i = 1; i <= cols.length; i++) i: const FlexColumnWidth(),
        },
        children: [
          TableRow(children: [
            cell('', align: TextAlign.start),
            for (final n in names) cell(n, bold: true),
          ]),
          row('Trades', (s) => '${s.trades}'),
          row('Win rate', (s) => s.trades == 0 ? '—' : '${s.winRate.toStringAsFixed(0)}%'),
          row('Net after fees', (s) => s.trades == 0 ? '—' : _usd(s.netUsd),
              (s) => s.trades == 0 ? null : changeColor(s.netUsd)),
          row('Average win', (s) => pct(s.avgWinPct, s.wins > 0), (_) => upColor),
          row('Average loss', (s) => pct(s.avgLossPct, s.trades - s.wins > 0), (_) => downColor),
        ],
      ),
      const SizedBox(height: 8),
      if (isScalp(bot.settings) || tiers.longNow.trades + tiers.long.trades > 0)
        Text(verdict(), style: const TextStyle(color: Colors.white54, fontSize: 12)),
      if (isTrend(bot.settings))
        Text(
          'Trend wins only about 1 in 3 trades in the backtest: many small losses, a few big '
          'winners. Judge it after 50+ trades, not after a few.',
          style: const TextStyle(color: Colors.white54, fontSize: 12),
        ),
    ]);
  }
}

class _BacktestCard extends StatelessWidget {
  const _BacktestCard();

  @override
  Widget build(BuildContext context) {
    Widget row(String name, String avg, String win, Color color) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(children: [
            Expanded(child: Text(name, style: const TextStyle(fontSize: 13))),
            SizedBox(width: 64, child: Text(win, textAlign: TextAlign.end, style: const TextStyle(fontSize: 13))),
            SizedBox(
                width: 72,
                child: Text(avg,
                    textAlign: TextAlign.end,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: color))),
          ]),
        );
    return _Section(title: 'Backtest: 6 months, 30 coins, fees included', children: [
      Row(children: const [
        Expanded(child: Text('Strategy', style: TextStyle(color: Colors.white54, fontSize: 12))),
        SizedBox(
            width: 64,
            child: Text('Wins', textAlign: TextAlign.end, style: TextStyle(color: Colors.white54, fontSize: 12))),
        SizedBox(
            width: 72,
            child: Text('Per trade',
                textAlign: TextAlign.end, style: TextStyle(color: Colors.white54, fontSize: 12))),
      ]),
      row('Trend 4h breakout', '+1.1%', '35%', upColor),
      row('Scalp 5m (old default)', '−0.24%', '27%', downColor),
      row('Dip-buy 15m (RSI2)', '−0.20%', '38%', downColor),
      const SizedBox(height: 8),
      const Text(
        'Trend made money overall, but most of it in one strong month; it lost a little in the '
        'others and stayed out while BTC fell. Past results do not guarantee future ones: paper '
        'trade it first.',
        style: TextStyle(color: Colors.white54, fontSize: 12),
      ),
    ]);
  }
}

class _PatternCard extends StatelessWidget {
  final PaperBot bot;
  const _PatternCard({required this.bot});

  @override
  Widget build(BuildContext context) {
    final list = patternStatsOf(bot.trades);
    final losing = losingPatterns(bot.trades);
    final untagged = bot.trades.where((t) => t.patterns.isEmpty).length;
    return _Section(title: 'Patterns it has traded', children: [
      const Text(
        'Every buy records the chart and candle patterns present at that moment (cup and handle, '
        'double bottom, bull flag, hammer, ...). Each pattern needs $patternMinTrades trades before '
        'its result counts.',
        style: TextStyle(color: Colors.white54, fontSize: 12),
      ),
      const SizedBox(height: 8),
      if (list.isEmpty)
        const Text('No pattern trades yet.', style: TextStyle(color: Colors.white70)),
      for (final p in list)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(children: [
            Icon(
              p.stats.trades < patternMinTrades
                  ? Icons.hourglass_empty
                  : (p.stats.netUsd > 0 ? Icons.trending_up : Icons.trending_down),
              size: 16,
              color: p.stats.trades < patternMinTrades
                  ? Colors.white38
                  : (p.stats.netUsd > 0 ? upColor : downColor),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(p.name, style: const TextStyle(fontSize: 13)),
                Text(
                  '${p.stats.trades} trades · ${p.stats.winRate.toStringAsFixed(0)}% wins'
                  '${p.stats.trades < patternMinTrades ? ' · still learning' : ''}'
                  '${losing.contains(p.name) ? (bot.settings.skipLosingPatterns ? ' · losing, skipped' : ' · losing') : ''}',
                  style: const TextStyle(color: Colors.white38, fontSize: 11),
                ),
              ]),
            ),
            Text('avg ${fmtPct(p.stats.avgPct)}',
                style: TextStyle(fontSize: 12, color: changeColor(p.stats.avgPct))),
          ]),
        ),
      if (untagged > 0)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text('$untagged trades had no pattern (or were made before patterns were recorded).',
              style: const TextStyle(color: Colors.white38, fontSize: 11)),
        ),
    ]);
  }
}

class _LearningCard extends StatelessWidget {
  final PaperBot bot;
  const _LearningCard({required this.bot});

  @override
  Widget build(BuildContext context) {
    final list = bot.insights;
    final ready = list.where((i) => i.enoughData).toList();
    return _Section(title: 'What it is learning', children: [
      const Text(
        'For each signal, compares trades where it was strong with trades where it was weak. '
        'A positive edge means that signal helps pick winners.',
        style: TextStyle(color: Colors.white54, fontSize: 12),
      ),
      const SizedBox(height: 8),
      if (ready.isEmpty)
        Text(
          'Not enough trades yet. Each signal needs at least ${Insight.minPerGroup} strong and '
          '${Insight.minPerGroup} weak trades (${bot.trades.length} trades so far).',
          style: const TextStyle(color: Colors.white70),
        ),
      for (final i in ready)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(children: [
            Icon(i.edge > 0.05 ? Icons.trending_up : (i.edge < -0.05 ? Icons.trending_down : Icons.remove),
                size: 16,
                color: i.edge > 0.05 ? upColor : (i.edge < -0.05 ? downColor : Colors.white38)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${i.category}: strong ${i.strongWinRate.toStringAsFixed(0)}% wins (${i.strongN}) · '
                'weak ${i.weakWinRate.toStringAsFixed(0)}% (${i.weakN})',
                style: const TextStyle(fontSize: 13),
              ),
            ),
            Text('edge ${fmtPct(i.edge)}',
                style: TextStyle(fontSize: 12, color: changeColor(i.edge))),
          ]),
        ),
    ]);
  }
}

class _SelfLearnCard extends StatelessWidget {
  final PaperBot bot;
  const _SelfLearnCard({required this.bot});

  @override
  Widget build(BuildContext context) {
    final n = learnTrades(bot.trades).length;
    final m = bot.model;
    final by = statsByLearn(bot.trades);
    const labels = {
      'learning': 'Learning phase (took all)',
      'approved': 'Approved by the model',
      'explore': 'Rejected, tested anyway',
    };
    String line(BotStats s) => '${s.trades} trades · ${s.winRate.toStringAsFixed(0)}% wins · '
        'avg ${fmtPct(s.avgPct)} · ${s.netUsd >= 0 ? '+' : '−'}\$${s.netUsd.abs().toStringAsFixed(2)}';
    final ap = by['approved'], ex = by['explore'];
    return _Section(title: 'Self-learning', children: [
      if (m == null) ...[
        Text('Learning: $n of $learnMinTrades closed trades. Until then it takes every setup to '
            'collect data, so expect losses in this phase.',
            style: const TextStyle(color: Colors.white70)),
        const SizedBox(height: 6),
        LinearProgressIndicator(value: (n / learnMinTrades).clamp(0, 1).toDouble()),
      ] else
        Text('Model ready: trained on ${m.trainedOn} trades. It now takes only setups with a win '
            'chance of 50%+ and a positive expected result, and tests ${(learnExplore * 100).round()}% '
            'of the rejected ones to keep checking itself. It retrains after every closed trade.',
            style: const TextStyle(color: Colors.white70)),
      const SizedBox(height: 10),
      for (final e in by.entries)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(labels[e.key]!, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
            Text(line(e.value), style: TextStyle(fontSize: 13, color: changeColor(e.value.netUsd))),
          ]),
        ),
      if (ap != null && ex != null && ap.trades >= 20 && ex.trades >= 10)
        Text(
          ap.avgPct > ex.avgPct
              ? 'The model is working: approved trades do better than rejected ones.'
              : 'Not working yet: approved trades do no better than rejected ones.',
          style: TextStyle(fontSize: 12, color: ap.avgPct > ex.avgPct ? upColor : const Color(0xFFFFB300)),
        ),
      if (m != null) ...[
        const SizedBox(height: 8),
        const Text('What it learned', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
        for (final l in m.lessons())
          Text('• $l', style: const TextStyle(fontSize: 13, color: Colors.white70)),
      ],
      const SizedBox(height: 8),
      const Text(
        'In the backtest (6 months, 50 coins) learning lifted these setups from −0.24% to about '
        'break-even per trade, and to +0.4% on trades while BTC was falling, but only after it had '
        'enough trades. It picks the better trades; it cannot promise profit.',
        style: TextStyle(color: Colors.white38, fontSize: 11),
      ),
    ]);
  }
}

class _SettingsCard extends StatelessWidget {
  final PaperBot bot;
  const _SettingsCard({required this.bot});

  @override
  Widget build(BuildContext context) {
    final s = bot.settings;
    Widget pick<T>(String label, T value, List<T> options, String Function(T) show,
            void Function(T) set) =>
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [
            Expanded(child: Text(label, style: const TextStyle(color: Colors.white70))),
            DropdownButton<T>(
              value: value,
              underline: const SizedBox.shrink(),
              items: options
                  .map((o) => DropdownMenuItem<T>(value: o, child: Text(show(o))))
                  .toList(),
              onChanged: (v) {
                if (v != null) bot.updateSettings((_) => set(v));
              },
            ),
          ]),
        );
    final sizes = {5.0, 7.0, 10.0, 20.0, 50.0, s.tradeSize}.toList()..sort();
    final limits = {2.0, 3.0, 5.0, 10.0, 20.0, s.dailyLossLimit}.toList()..sort();
    return _Section(title: 'Settings', children: [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Start automatically when I open the app'),
        value: s.autoStart,
        onChanged: (v) => bot.updateSettings((x) => x.autoStart = v),
      ),
      pick<String>('Strategy', s.strategy, const ['learn', 'trend', 'scalp'],
          (v) => const {
                'learn': 'Self-learning (all markets)',
                'trend': 'Trend 4h (tested best)',
                'scalp': 'Scalp 5m (tested: loses)',
              }[v]!,
          (v) => s.strategy = v),
      if (isLearn(s))
        const Text(
            'Self-learning holds up to $learnMaxOpen paper trades at once, so it collects data faster.',
            style: TextStyle(color: Colors.white38, fontSize: 11)),
      if (isScalp(s)) ...[
      pick<bool>('Enter on', s.enterOnLong, [false, true],
          (v) => v ? 'LONG and above' : 'LONG NOW only', (v) => s.enterOnLong = v),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Buy on chart patterns'),
        subtitle: const Text('Also buys a bullish chart pattern when the score is 50+',
            style: TextStyle(fontSize: 12)),
        value: s.patternTrades,
        onChanged: (v) => bot.updateSettings((x) => x.patternTrades = v),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Skip losing patterns'),
        subtitle: const Text('Avoids patterns that lost money over $patternMinTrades+ trades',
            style: TextStyle(fontSize: 12)),
        value: s.skipLosingPatterns,
        onChanged: (v) => bot.updateSettings((x) => x.skipLosingPatterns = v),
      ),
      ],
      pick<double>('Trade size', s.tradeSize, sizes, (v) => '\$${v.toStringAsFixed(0)}',
          (v) => s.tradeSize = v),
      pick<int>('Max open trades', s.maxOpen, [1, 2, 3, 5], (v) => '$v', (v) => s.maxOpen = v),
      pick<double>('Daily loss limit', s.dailyLossLimit, limits, (v) => '\$${v.toStringAsFixed(0)}',
          (v) => s.dailyLossLimit = v),
      if (isScalp(s))
        pick<int>('Close trade after', s.timeLimitMin, [30, 60, 120], (v) => '$v min',
            (v) => s.timeLimitMin = v),
      pick<int>('Coins to scan', s.topN, [30, 50, 80, 120], (v) => 'top $v', (v) => s.topN = v),
    ]);
  }
}

class _Journal extends StatelessWidget {
  final PaperBot bot;
  const _Journal({required this.bot});

  @override
  Widget build(BuildContext context) {
    final recent = bot.trades.take(50).toList();
    return _Section(title: 'Trade journal', children: [
      if (recent.isEmpty)
        const Text('Closed trades appear here.', style: TextStyle(color: Colors.white54)),
      for (final t in recent)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(children: [
            Icon(t.win ? Icons.check_circle : Icons.cancel,
                size: 16, color: t.win ? upColor : downColor),
            const SizedBox(width: 8),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${t.base} · ${t.reason}', style: const TextStyle(fontSize: 13)),
                Text(
                  '${_hm(t.entryTime)} → ${_hm(t.exitTime)} · ${_held(t.duration)} · '
                  '${t.learn.isNotEmpty ? '${t.tier} · ${_learnTag(t.learn, t.chance)}' : t.tier == 'Trend' ? 'Trend' : '${t.tier} ${t.score}'}',
                  style: const TextStyle(color: Colors.white38, fontSize: 11),
                ),
                if (t.patterns.isNotEmpty)
                  Text(t.patterns.join(', '),
                      style: const TextStyle(color: Color(0xFF80CBC4), fontSize: 11)),
              ]),
            ),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Text(_usd(t.netUsd), style: TextStyle(color: changeColor(t.netUsd), fontSize: 13)),
              Text(fmtPct(t.netPct),
                  style: TextStyle(color: changeColor(t.netPct), fontSize: 11)),
            ]),
          ]),
        ),
      if (bot.trades.length > recent.length)
        Text('Showing the latest 50 of ${bot.trades.length} trades.',
            style: const TextStyle(color: Colors.white38, fontSize: 11)),
    ]);
  }
}

String _hm(DateTime t) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(t.day)}.${two(t.month)} ${two(t.hour)}:${two(t.minute)}';
}
