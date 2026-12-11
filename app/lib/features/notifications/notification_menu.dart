import 'package:flutter/material.dart';

import '../../core/theme.dart';
import 'notification_view.dart';

/// The page's single three-dot menu: Filter, Sort and Mark all as read.
class NotificationMenu extends StatelessWidget {
  const NotificationMenu({super.key, required this.view, required this.types, required this.canMarkAll, required this.onView, required this.onMarkAll});
  final NoteView view;

  /// Types present in the loaded notifications.
  final List<String> types;
  final bool canMarkAll;
  final ValueChanged<NoteView> onView;
  final VoidCallback onMarkAll;

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
        tooltip: 'Filter, sort and mark as read',
        icon: const Icon(Icons.more_vert),
        color: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: AppColors.border)),
        onSelected: (choice) {
          switch (choice) {
            case 'filter':
              _filter(context);
            case 'sort':
              _sort(context);
            default:
              onMarkAll();
          }
        },
        itemBuilder: (_) => [
          _item('filter', Icons.filter_list, 'Filter'),
          _item('sort', Icons.swap_vert, 'Sort'),
          _item('read', Icons.done_all, 'Mark all as read', enabled: canMarkAll),
        ],
      );

  PopupMenuItem<String> _item(String value, IconData icon, String label, {bool enabled = true}) => PopupMenuItem(
        value: value,
        enabled: enabled,
        child: Row(children: [
          Icon(icon, size: 20, color: enabled ? AppColors.foreground : AppColors.mutedForeground),
          const SizedBox(width: 12),
          Flexible(child: Text(label)),
        ]),
      );

  Future<void> _sheet(BuildContext context, String title, List<Widget> Function(StateSetter) children) => showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        useRootNavigator: true,
        builder: (sheet) => SafeArea(
          child: Padding(
            padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(sheet).bottom),
            child: StatefulBuilder(
              builder: (context, setSheet) => SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 12),
                  ...children(setSheet),
                ]),
              ),
            ),
          ),
        ),
      );

  void _sort(BuildContext context) => _sheet(
        context,
        'Sort by',
        (_) => [
          for (final s in NoteSort.values)
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              title: Text(s.label),
              trailing: s == view.sort ? Icon(Icons.check, color: AppColors.primary) : null,
              onTap: () {
                Navigator.of(context, rootNavigator: true).pop();
                onView(view.copyWith(sort: s));
              },
            ),
        ],
      );

  void _filter(BuildContext context) {
    var next = view;
    final search = TextEditingController(text: view.query);
    _sheet(context, 'Filter', (setSheet) {
      // Applied at once, so the list behind updates as you choose.
      void set(NoteView v) {
        setSheet(() => next = v);
        onView(v);
      }

      Widget chip(String label, bool selected, VoidCallback onTap) => FilterChip(
            label: Text(label),
            selected: selected,
            showCheckmark: false,
            selectedColor: AppColors.primary.withValues(alpha: 0.14),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
            onSelected: (_) => onTap(),
          );

      Widget heading(String s) => Padding(
            padding: const EdgeInsets.only(top: 16, bottom: 8),
            child: Text(s, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.mutedForeground)),
          );

      return [
        TextField(
          controller: search,
          decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search title or message'),
          onChanged: (v) => set(next.copyWith(query: v)),
        ),
        heading('Status'),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final r in NoteRead.values) chip(r.label, next.read == r, () => set(next.copyWith(read: r))),
        ]),
        if (types.isNotEmpty) ...[
          heading('Type'),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final type in types)
              chip(typeLabel(type), next.types.contains(type), () {
                final chosen = {...next.types};
                if (!chosen.remove(type)) chosen.add(type);
                set(next.copyWith(types: chosen));
              }),
          ]),
        ],
        const SizedBox(height: 20),
        Row(children: [
          Expanded(
            child: OutlinedButton(
              onPressed: () {
                search.clear();
                set(NoteView(sort: next.sort));
              },
              child: const Text('Clear'),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(child: FilledButton(onPressed: () => Navigator.of(context, rootNavigator: true).pop(), child: const Text('Done'))),
        ]),
      ];
    });
  }
}
