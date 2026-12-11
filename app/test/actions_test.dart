import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pesowise_employee/features/dashboard/action_bar.dart';

void main() {
  testWidgets('dashboard actions fit narrow screens and large text', (tester) async {
    for (final width in [280.0, 360.0, 800.0]) {
      for (final scale in [1.0, 2.0]) {
        tester.view.physicalSize = Size(width, 800);
        tester.view.devicePixelRatio = 1;
        var tapped = '';
        await tester.pumpWidget(MaterialApp(
          builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
          home: Scaffold(
            body: ListView(padding: const EdgeInsets.all(16), children: [
              DashboardActions(
                primary: (Icons.add, 'Add Expense', () => tapped = 'add'),
                secondary: [
                  (Icons.library_add_outlined, 'Submit multiple', () => tapped = 'many'),
                  (Icons.undo, 'Return Money', () => tapped = 'return'),
                ],
              ),
            ]),
          ),
        ));
        expect(tester.takeException(), isNull, reason: '$width x$scale');
        for (final (label, key) in [('Add Expense', 'add'), ('Submit multiple', 'many'), ('Return Money', 'return')]) {
          await tester.tap(find.text(label));
          expect(tapped, key);
        }
      }
    }
    tester.view.reset();
  });
}
