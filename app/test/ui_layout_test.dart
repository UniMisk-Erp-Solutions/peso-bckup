import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pesowise_employee/features/analytics/analytics_charts.dart';
import 'package:pesowise_employee/features/expenses/common.dart';
import 'package:pesowise_employee/widgets/ui.dart';

const _long = 'Venkatanarasimharajuvaripeta Subramanian travel reimbursement';
const _amount = '-₹12,34,56,789.00';
const _sizes = [Size(280, 640), Size(360, 800), Size(800, 1280), Size(568, 320)];

Future<void> _everywhere(WidgetTester tester, Widget Function() page, [Future<void> Function()? then]) async {
  for (final size in _sizes) {
    for (final scale in [1.0, 2.0]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(MaterialApp(
        key: UniqueKey(),
        builder: (context, child) =>
            MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
        home: Scaffold(body: page()),
      ));
      await tester.pumpAndSettle();
      await then?.call();
      expect(tester.takeException(), isNull, reason: '$size x$scale');
    }
  }
  tester.view.reset();
}

void main() {
  testWidgets('shared widgets fit every screen and text size', (tester) async {
    await _everywhere(
      tester,
      () => AppPage(children: [
        const PageTitle(_long, subtitle: _long),
        const AppCard(title: _long, trailing: CappedValue(child: Text(_amount)), child: InfoRow(_long, _amount)),
        const Row(children: [Expanded(child: Text(_long)), CappedValue(fraction: 0.4, child: Text(_amount))]),
        const ExpenseBadge('level_1_verified', corrected: true),
        const Field(_long, _amount, big: true),
        const EmptyState(_long),
        RankBars(items: const [(label: _long, value: 123456789, color: Colors.blue, detail: _long)]),
        const PieSummary(slices: [(label: _long, value: 5, color: Colors.blue, detail: _amount)]),
      ]),
    );
  });

  testWidgets('long confirm dialog and toast fit', (tester) async {
    late BuildContext page;
    Widget build() => Builder(builder: (context) {
          page = context;
          return const SizedBox.expand();
        });
    await _everywhere(tester, build, () async {
      confirmDialog(page, title: _long, message: '$_long $_long $_long', confirmLabel: 'Withdraw');
      await tester.pumpAndSettle();
    });
    await _everywhere(tester, build, () async {
      showToast(page, _long, message: '$_long $_long $_long');
      await tester.pumpAndSettle();
    });
  });
}
