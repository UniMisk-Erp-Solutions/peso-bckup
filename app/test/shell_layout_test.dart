import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pesowise_employee/features/shell/glass_nav.dart';
import 'package:pesowise_employee/features/shell/top_bar.dart';

void main() {
  const sizes = [Size(280, 640), Size(320, 568), Size(360, 800), Size(411, 914), Size(800, 1280), Size(1280, 800), Size(800, 360), Size(568, 320)];

  testWidgets('top bar and menu fit every screen size and text size', (tester) async {
    for (final size in sizes) {
      for (final scale in [1.0, 1.3, 2.0]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        var tapped = -1;
        await tester.pumpWidget(MaterialApp(
          builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
          home: Scaffold(
            body: Column(children: [
              TopBar(
                title: 'Notification Settings',
                organization: 'A Very Long Organisation Name Private Limited',
                name: 'Venkatanarasimharajuvaripeta Subramanian',
                role: 'Employee',
                balance: '-₹12,34,56,789.00',
                negative: true,
                unread: 250,
                onNotifications: () {},
                onHelp: () {},
                onProfile: () {},
              ),
              const Spacer(),
            ]),
            bottomNavigationBar: GlassNavBar(
              index: 4,
              onTap: (i) => tapped = i,
              items: const [
                NavItem(Icons.home_outlined, 'Home'),
                NavItem(Icons.receipt_long_outlined, 'Expenses'),
                NavItem(Icons.add, 'New'),
                NavItem(Icons.settings_outlined, 'Settings'),
                NavItem(Icons.more_horiz, 'More', count: 250),
              ],
            ),
          ),
        ));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$size x$scale');
        expect(find.text('99+'), findsNWidgets(2), reason: '$size x$scale');
        await tester.tap(find.text('Expenses'));
        expect(tapped, 1, reason: '$size x$scale');
      }
    }
    tester.view.reset();
  });
}
