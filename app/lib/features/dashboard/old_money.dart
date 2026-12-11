import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/db.dart';
import '../../core/session.dart';
import '../../widgets/ui.dart';

const _emerald = Color(0xFF1C4A3A);
const _emerald2 = Color(0xFF2C6B53);
const _brass = Color(0xFFB08D4F);
const _brassSoft = Color(0xFFD8C39A);
const _rose = Color(0xFF9E4A4A);
const _muted = Color(0xFF8A8478);
const _line = Color(0xFFE7E2D8);
const _ink = Color(0xFF1C1A16);
const _track = Color(0xFFEEE9DF);
const _ivory = Color(0xFFF2EFE8);
const _cardInk = Color(0xFFEFE9DA);
const _donutColors = [_emerald, _brass, _emerald2, _brassSoft, _rose, _muted];
const _approved = {'approved', 'paid', 'verified', 'level_1_verified', 'level_2_verified'};

String _om(String key, [Map<String, Object?>? args]) => t('dashboard:oldMoney.$key', args);
TextStyle _serif(double size, [Color color = _ink]) =>
    TextStyle(fontFamily: 'serif', fontSize: size, fontWeight: FontWeight.w500, color: color);
const _k = TextStyle(fontSize: 11, letterSpacing: 1.5, color: _muted);
const _small = TextStyle(fontSize: 12, color: _muted);

/// Stable 4-digit number derived from the user id, as the website.
String _digits(String seed) {
  var h = 0;
  for (final c in seed.codeUnits) {
    h = (h * 31 + c) & 0xFFFFFFFF;
  }
  return '${h % 10000}'.padLeft(4, '0');
}

String _capitalize(String s) => s.split(' ').map((w) => w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1)}').join(' ');

/// The website's optional "Old Money" dashboard, as a phone shows it.
class OldMoneyDashboard extends StatefulWidget {
  const OldMoneyDashboard({super.key});
  @override
  State<OldMoneyDashboard> createState() => _OldMoneyDashboardState();
}

class _OldMoneyDashboardState extends State<OldMoneyDashboard> {
  List<Map<String, dynamic>>? _rows;
  String? _employeeId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final now = DateTime.now();
    try {
      final rows = await db
          .from('expenses')
          .select('id, title, total_amount, category, status, created_at')
          .eq('organization_id', session.organizationId!)
          .eq('user_id', session.userId)
          .gte('created_at', DateTime(now.year, now.month - 4).toUtc().toIso8601String())
          .order('created_at', ascending: false)
          .limit(500);
      final p = await db.from('profiles').select('employee_id').eq('user_id', session.userId).maybeSingle();
      if (mounted) {
        setState(() {
          _rows = rows;
          _employeeId = p?['employee_id'] as String?;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _rows = []);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    if (rows == null) return const ColoredBox(color: _ivory, child: LoadingView());
    final now = DateTime.now();
    final monthStart = DateTime(now.year, now.month);
    final months = [for (var i = 4; i >= 0; i--) DateTime(now.year, now.month - i)];
    final submitted = List<num>.filled(5, 0);
    final settled = List<num>.filled(5, 0);
    final categories = <String, num>{};
    num spent = 0, approved = 0, pending = 0, largest = 0;
    var count = 0;
    for (final r in rows) {
      final amount = toNum(r['total_amount']);
      final created = parseDate(r['created_at'])!;
      final done = _approved.contains(r['status']);
      final i = months.indexWhere((m) => m.year == created.year && m.month == created.month);
      if (i >= 0) {
        submitted[i] += amount;
        if (done) settled[i] += amount;
      }
      if (!created.isBefore(monthStart)) {
        spent += amount;
        count++;
        if (amount > largest) largest = amount;
        done ? approved += amount : pending += amount;
        var c = ((r['category'] as String?) ?? 'Other').trim();
        if (c.isEmpty) c = 'Other';
        categories[c] = (categories[c] ?? 0) + amount;
      }
    }
    final top = (categories.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).take(6).toList();
    final delta = submitted[3] > 0 ? (submitted[4] - submitted[3]) / submitted[3] * 100 : 0;
    final balance = session.balance ?? 0;
    final available = math.max<num>(0, balance);
    final denom = spent + available;
    final budget = denom > 0 ? math.min(1.0, (spent / denom * 100).round() / 100) : 0.0;
    final total = top.fold<num>(0, (s, e) => s + e.value);
    final month = formatDate(now, 'MMM');
    final history = session.hasFlag('employee_transfer_history');
    final name = session.userName.contains('@') ? session.userName.split('@').first : session.userName;
    final firstName = name.trim().isEmpty ? _om('memberFallback') : name.trim().split(RegExp(r'\s+')).first;
    final greeting = _om(now.hour < 12 ? 'greetingMorning' : (now.hour < 18 ? 'greetingAfternoon' : 'greetingEvening'));
    final cardNumber = session.hasFlag('employee_id_login') && (_employeeId?.isNotEmpty ?? false) ? _employeeId! : _digits(session.userId);

    return ColoredBox(
      color: _ivory,
      child: AppPage(onRefresh: _load, children: [
        Text('${formatDate(now, 'MMMM yyyy')} · ${_om('overview')}'.toUpperCase(),
            style: const TextStyle(fontSize: 11, letterSpacing: 3, color: _brass, fontWeight: FontWeight.w600)),
        const SizedBox(height: 7),
        Text.rich(
          TextSpan(text: '$greeting, ', children: [
            TextSpan(text: firstName, style: const TextStyle(fontStyle: FontStyle.italic, color: _emerald)),
          ]),
          style: _serif(22),
        ),
        const SizedBox(height: 8),
        Text(_om('subtitle'), style: const TextStyle(fontSize: 13, color: _muted)),
        const SizedBox(height: 18),
        Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
            decoration: BoxDecoration(color: Colors.white, border: Border.all(color: _line), borderRadius: BorderRadius.circular(12)),
            child: Text(formatDate(now, 'MMM yyyy'), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: _ink)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: _emerald,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 19, vertical: 11),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: () => context.go('/expenses/new'),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.add, size: 15),
              const SizedBox(width: 8),
              Flexible(child: Text(_om('record'), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
            ]),
          ),
        ]),
        const SizedBox(height: 28),
        _statRow(context, [
          ('${_om('transactions')} · $month', '$count'),
          (_om('avgExpense'), formatINR(count > 0 ? (spent / count).round() : 0)),
        ]),
        const SizedBox(height: 12),
        _statRow(context, [
          (_om('approvedRate'), '${spent > 0 ? (approved / spent * 100).round() : 0}%'),
          ('${_om('largest')} · $month', formatINR(largest)),
        ]),
        const SizedBox(height: 24),
        _walletCard(available, cardNumber, rows.isEmpty ? '—' : formatDate(rows.first['created_at'], 'dd MMM yy')),
        const SizedBox(height: 14),
        _panel(
          _om('netPosition'),
          link: history ? _om('balanceHistory') : null,
          onLink: () => context.go('/balance-history'),
          [
            Text(_om('availableBalance'), style: _small),
            const SizedBox(height: 6),
            _fit(formatINR(balance), _serif(28)),
            if (delta != 0)
              Text('${delta > 0 ? '▲' : '▼'} ${_om('spendVsLastMonth', {'pct': delta.abs().toStringAsFixed(1)})}',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: delta > 0 ? _rose : _emerald2)),
            Container(
              margin: const EdgeInsets.symmetric(vertical: 16),
              padding: const EdgeInsets.symmetric(vertical: 14),
              decoration: const BoxDecoration(border: Border.symmetric(horizontal: BorderSide(color: _line))),
              child: Wrap(spacing: 16, runSpacing: 8, children: [
                _figure('${_om('spent')} · $month', formatINR(spent), _rose),
                _figure(_om('approved'), formatINR(approved), _emerald2),
              ]),
            ),
            Semantics(label: _om('barsAriaLabel'), child: _bars(months, submitted, settled)),
            const SizedBox(height: 16),
            Wrap(spacing: 20, runSpacing: 4, children: [_key(_emerald, _om('submitted')), _key(_brassSoft, _om('approved'))]),
          ],
        ),
        const SizedBox(height: 14),
        _panel(_om('monthlySpend'), [
          Wrap(alignment: WrapAlignment.spaceBetween, spacing: 12, runSpacing: 8, children: [
            _figure(_om('spent'), formatINR(spent), _ink),
            _figure(_om('available'), formatINR(available), _emerald2, end: true),
          ]),
          const SizedBox(height: 14),
          Container(
            height: 7,
            alignment: Alignment.centerLeft,
            decoration: BoxDecoration(color: _track, borderRadius: BorderRadius.circular(5)),
            child: FractionallySizedBox(
              widthFactor: budget,
              heightFactor: 1,
              child: DecoratedBox(
                decoration: BoxDecoration(gradient: const LinearGradient(colors: [_emerald, _brass]), borderRadius: BorderRadius.circular(5)),
              ),
            ),
          ),
          const SizedBox(height: 10),
          LayoutBuilder(builder: (context, box) {
            final width = math.max(0.0, box.maxWidth - 3);
            Widget seg(num v, Color c) => Container(
                  width: spent > 0 ? math.max(2.0, width * (v / spent).clamp(0, 1)) : 2,
                  height: 7,
                  decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(4)),
                );
            return Row(children: [seg(approved, _emerald), const SizedBox(width: 3), Flexible(child: seg(pending, _brassSoft))]);
          }),
          const SizedBox(height: 12),
          Wrap(spacing: 20, runSpacing: 4, children: [
            _key(_emerald, _om('approvedWithAmount', {'amount': formatINR(approved)})),
            _key(_brassSoft, _om('pendingWithAmount', {'amount': formatINR(pending)})),
          ]),
        ]),
        const SizedBox(height: 24),
        _panel('${_om('whereItWent')} · $month', [
          if (total > 0) ...[
            Center(
              child: SizedBox(
                width: 120,
                height: 120,
                child: CustomPaint(
                  painter: _Donut([for (final e in top) e.value / total]),
                  child: Padding(
                    padding: const EdgeInsets.all(18),
                    child: Center(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          Text(_om('total').toUpperCase(), style: const TextStyle(fontSize: 10, letterSpacing: 2, color: _muted)),
                          Text(formatINR(total), style: _serif(20)),
                        ]),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 22),
            for (var i = 0; i < top.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 11),
                child: Row(children: [
                  _dot(_donutColors[i]),
                  const SizedBox(width: 10),
                  Expanded(child: Text(_capitalize(top[i].key), style: const TextStyle(fontSize: 13, color: _ink))),
                  const SizedBox(width: 8),
                  CappedValue(fraction: 0.4, child: Text(formatINR(top[i].value), style: const TextStyle(fontSize: 13, color: _muted))),
                ]),
              ),
          ] else
            Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text(_om('noSpending'), style: const TextStyle(fontSize: 13, color: _muted))),
        ]),
        const SizedBox(height: 14),
        _panel(
          _om('recentActivity'),
          link: _om('history'),
          onLink: () => context.go('/expenses'),
          [
            if (rows.isEmpty)
              Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text(_om('noRecentActivity'), style: const TextStyle(fontSize: 13, color: _muted))),
            for (final (i, r) in rows.take(6).indexed) _tx(r, first: i == 0),
          ],
        ),
      ]),
    );
  }

  Widget _fit(String text, TextStyle style) => FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(text, style: style));

  Widget _statRow(BuildContext context, List<(String, String)> items) {
    final cards = [
      for (final (label, value) in items)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(color: Colors.white, border: Border.all(color: _line), borderRadius: BorderRadius.circular(18)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label.toUpperCase(), style: _k),
            const SizedBox(height: 6),
            _fit(value, _serif(18)),
          ]),
        ),
    ];
    if (MediaQuery.textScalerOf(context).scale(10) > 13) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [cards[0], const SizedBox(height: 12), cards[1]]);
    }
    return IntrinsicHeight(
      child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(child: cards[0]),
        const SizedBox(width: 12),
        Expanded(child: cards[1]),
      ]),
    );
  }

  Widget _walletCard(num available, String number, String lastDebit) {
    const k = TextStyle(fontSize: 10, letterSpacing: 2, color: _brassSoft);
    const digits = TextStyle(fontSize: 13, letterSpacing: 2, color: _cardInk);
    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment(-0.5, -1),
            end: Alignment(0.5, 1),
            colors: [Color(0xFF20322B), _emerald, Color(0xFF14352A)],
            stops: [0, 0.6, 1],
          ),
        ),
        child: CustomPaint(
          painter: _Stripes(),
          child: Container(
            constraints: const BoxConstraints(minHeight: 160),
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(18), border: Border.all(color: _brassSoft.withValues(alpha: 0.18))),
            child: Column(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.spaceBetween, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Expanded(child: Text(_om('wallet').toUpperCase(), style: k)),
                const SizedBox(width: 8),
                const Text('VISA', style: TextStyle(fontFamily: 'serif', fontStyle: FontStyle.italic, fontSize: 19, color: _brassSoft)),
              ]),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(_om('availableBalance').toUpperCase(), style: k),
                  const SizedBox(height: 4),
                  _fit(formatINR(available), _serif(24, _cardInk)),
                ]),
              ),
              Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, runSpacing: 6, children: [
                Text('•••• $number', style: digits),
                Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Text(_om('lastDebit').toUpperCase(), style: const TextStyle(fontSize: 8, letterSpacing: 2, color: _brassSoft)),
                  Text(lastDebit, style: digits),
                ]),
              ]),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _panel(String title, List<Widget> children, {String? link, VoidCallback? onLink}) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: Colors.white, border: Border.all(color: _line), borderRadius: BorderRadius.circular(18)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text(title.toUpperCase(), style: const TextStyle(fontSize: 13, letterSpacing: 0.4, color: _muted, fontWeight: FontWeight.w600))),
            if (link != null)
              Flexible(
                child: InkWell(
                  onTap: onLink,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Text(link, textAlign: TextAlign.right, style: const TextStyle(fontSize: 12.5, color: _brass, fontWeight: FontWeight.w600)),
                  ),
                ),
              ),
          ]),
          const SizedBox(height: 20),
          ...children,
        ]),
      );

  Widget _figure(String label, String value, Color color, {bool end = false}) => Column(
        crossAxisAlignment: end ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          Text(label.toUpperCase(), style: _k),
          const SizedBox(height: 5),
          Text(value, style: _serif(16, color)),
        ],
      );

  Widget _dot(Color c) => Container(width: 8, height: 8, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(2)));

  Widget _key(Color c, String label) => Row(mainAxisSize: MainAxisSize.min, children: [
        _dot(c),
        const SizedBox(width: 7),
        Flexible(child: Text(label, style: _small)),
      ]);

  Widget _bars(List<DateTime> months, List<num> submitted, List<num> settled) {
    final max = submitted.fold<num>(1, math.max);
    Widget bar(num v, Color c) => Container(
          width: 6,
          height: math.max(2.0, 60.0 * (v / max).clamp(0, 1)),
          decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(3)),
        );
    return Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
      for (var i = 0; i < months.length; i++)
        Expanded(
          child: Column(children: [
            SizedBox(
              height: 60,
              child: Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
                bar(submitted[i], _emerald),
                const SizedBox(width: 5),
                bar(settled[i], _brassSoft),
              ]),
            ),
            const SizedBox(height: 6),
            FittedBox(fit: BoxFit.scaleDown, child: Text(formatDate(months[i], 'MMM'), style: const TextStyle(fontSize: 11, color: _muted))),
          ]),
        ),
    ]);
  }

  Widget _tx(Map<String, dynamic> r, {required bool first}) {
    final status = '${r['status'] ?? ''}';
    final done = _approved.contains(status);
    final title = '${r['title'] ?? ''}';
    return InkWell(
      onTap: () => context.go('/expenses/${r['id']}'),
      child: Container(
        padding: EdgeInsets.only(top: first ? 2 : 13, bottom: 13),
        decoration: first ? null : const BoxDecoration(border: Border(top: BorderSide(color: _line))),
        child: Row(children: [
          Container(
            width: 38,
            height: 38,
            alignment: Alignment.center,
            decoration: BoxDecoration(border: Border.all(color: _line), borderRadius: BorderRadius.circular(10)),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(title.isEmpty ? '?' : title.characters.first.toUpperCase(),
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: _ink)),
            ),
          ),
          const SizedBox(width: 13),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title.isEmpty ? _om('expenseFallback') : title,
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: _ink)),
              Text(_capitalize('${r['category'] ?? 'expense'} · ${status.replaceAll('_', ' ')}'),
                  style: const TextStyle(fontSize: 11.5, color: _muted)),
            ]),
          ),
          const SizedBox(width: 8),
          CappedValue(
            child: Text('${done ? '' : '−'}${formatINR(toNum(r['total_amount']))}',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: done ? _emerald2 : _rose)),
          ),
        ]),
      ),
    );
  }
}

class _Donut extends CustomPainter {
  _Donut(this.parts);
  final List<num> parts;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / 36;
    final rect = Rect.fromCircle(center: size.center(Offset.zero), radius: 15.9155 * scale);
    Paint stroke(Color c) => Paint()
      ..color = c
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.4 * scale;
    canvas.drawArc(rect, 0, math.pi * 2, false, stroke(_track));
    var start = -math.pi / 2;
    for (var i = 0; i < parts.length; i++) {
      final sweep = parts[i].toDouble() * math.pi * 2;
      canvas.drawArc(rect, start, sweep, false, stroke(_donutColors[i % _donutColors.length]));
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(_Donut old) => true;
}

/// The thin diagonal lines on the wallet card.
class _Stripes extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = _brassSoft.withValues(alpha: 0.05)
      ..strokeWidth = 1;
    final lean = size.height * math.tan(25 * math.pi / 180);
    for (var x = 0.0; x < size.width + lean; x += 11) {
      canvas.drawLine(Offset(x, 0), Offset(x - lean, size.height), paint);
    }
  }

  @override
  bool shouldRepaint(_Stripes old) => false;
}
