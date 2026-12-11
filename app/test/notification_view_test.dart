import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pesowise_employee/features/notifications/notification_menu.dart';
import 'package:pesowise_employee/features/notifications/notification_view.dart';

void main() {
  final items = <Note>[
    {'id': 1, 'type': 'expense_approved', 'title': 'Approved', 'message': 'Cctv (₹1,200.00)', 'read': true, 'created_at': '2026-01-02T00:00:00'},
    {'id': 2, 'type': 'expense_rejected', 'title': 'Rejected', 'message': 'Food (₹50.00)', 'read': false, 'created_at': '2026-01-03T00:00:00'},
    {'id': 3, 'type': 'balance_added', 'title': 'Balance', 'message': 'Added', 'read': true, 'created_at': '2026-01-01T00:00:00'},
  ];
  List<int> ids(NoteView v) => [for (final n in v.apply(items)) n['id'] as int];

  test('sorts every way', () {
    expect(ids(const NoteView()), [2, 1, 3]);
    expect(ids(const NoteView(sort: NoteSort.oldest)), [3, 1, 2]);
    expect(ids(const NoteView(sort: NoteSort.unreadFirst)), [2, 1, 3]);
    expect(ids(const NoteView(sort: NoteSort.readFirst)), [1, 3, 2]);
    expect(ids(const NoteView(sort: NoteSort.titleAz)), [1, 3, 2]);
    expect(ids(const NoteView(sort: NoteSort.titleZa)), [2, 3, 1]);
    expect(ids(const NoteView(sort: NoteSort.type)), [3, 1, 2]);
    expect(ids(const NoteView(sort: NoteSort.amountHigh)), [1, 2, 3]);
    expect(ids(const NoteView(sort: NoteSort.amountLow)), [2, 1, 3]);
  });

  test('filters by status, type and words', () {
    expect(ids(const NoteView(read: NoteRead.unread)), [2]);
    expect(ids(const NoteView(read: NoteRead.read)), [1, 3]);
    expect(ids(const NoteView(types: {'balance_added'})), [3]);
    expect(ids(const NoteView(query: 'cctv')), [1]);
    expect(ids(const NoteView(read: NoteRead.unread, query: 'cctv')), isEmpty);
  });

  testWidgets('one menu opens filter, sort and mark all', (tester) async {
    var view = const NoteView();
    var marked = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, set) => NotificationMenu(
            view: view,
            types: const ['expense_approved'],
            canMarkAll: true,
            onView: (v) => set(() => view = v),
            onMarkAll: () => marked = true,
          ),
        ),
      ),
    ));
    Future<void> choose(String label) async {
      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await choose('Sort');
    await tester.tap(find.text('Oldest first'));
    await tester.pumpAndSettle();
    expect(view.sort, NoteSort.oldest);

    await choose('Filter');
    await tester.tap(find.text('Unread'));
    await tester.tap(find.text('Expense approved'));
    await tester.pumpAndSettle();
    expect(view.read, NoteRead.unread);
    expect(view.types, {'expense_approved'});
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();

    await choose('Mark all as read');
    expect(marked, isTrue);
  });
}
