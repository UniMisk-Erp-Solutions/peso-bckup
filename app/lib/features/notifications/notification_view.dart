/// Filtering and ordering of the loaded notifications, for the page's menu.
library;

typedef Note = Map<String, dynamic>;

enum NoteSort {
  newest('Newest first'),
  oldest('Oldest first'),
  unreadFirst('Unread first'),
  readFirst('Read first'),
  titleAz('Title A to Z'),
  titleZa('Title Z to A'),
  type('Group by type'),
  amountHigh('Amount: high to low'),
  amountLow('Amount: low to high');

  const NoteSort(this.label);
  final String label;
}

enum NoteRead {
  all('All'),
  unread('Unread'),
  read('Read');

  const NoteRead(this.label);
  final String label;
}

/// "expense_approved" → "Expense approved".
String typeLabel(String type) {
  final words = type.replaceAll('_', ' ').trim();
  return words.isEmpty ? 'Other' : '${words[0].toUpperCase()}${words.substring(1)}';
}

/// First rupee amount written in the message, if any.
double? amountOf(Note n) {
  final match = RegExp(r'₹\s*(-?[\d,]+(?:\.\d+)?)').firstMatch('${n['message'] ?? ''}');
  return match == null ? null : double.tryParse(match[1]!.replaceAll(',', ''));
}

class NoteView {
  const NoteView({this.sort = NoteSort.newest, this.read = NoteRead.all, this.types = const {}, this.query = ''});
  final NoteSort sort;
  final NoteRead read;

  /// Empty means every type.
  final Set<String> types;
  final String query;

  bool get filtered => read != NoteRead.all || types.isNotEmpty || query.trim().isNotEmpty;

  NoteView copyWith({NoteSort? sort, NoteRead? read, Set<String>? types, String? query}) =>
      NoteView(sort: sort ?? this.sort, read: read ?? this.read, types: types ?? this.types, query: query ?? this.query);

  List<Note> apply(List<Note> items) {
    final needle = query.trim().toLowerCase();
    final out = [
      for (final n in items)
        if ((read == NoteRead.all || (n['read'] == true) == (read == NoteRead.read)) &&
            (types.isEmpty || types.contains('${n['type']}')) &&
            (needle.isEmpty || '${n['title'] ?? ''} ${n['message'] ?? ''}'.toLowerCase().contains(needle)))
          n,
    ];

    String text(Note n, String key) => '${n[key] ?? ''}'.toLowerCase();
    // ISO timestamps order correctly as text.
    int newest(Note a, Note b) => text(b, 'created_at').compareTo(text(a, 'created_at'));
    int unread(Note n) => n['read'] == true ? 1 : 0;
    int amount(Note a, Note b, int direction) {
      final x = amountOf(a), y = amountOf(b);
      // Messages without an amount go last either way.
      if (x == null || y == null) return x == y ? 0 : (x == null ? 1 : -1);
      return x.compareTo(y) * direction;
    }

    int compare(Note a, Note b) => switch (sort) {
          NoteSort.newest => 0,
          NoteSort.oldest => -newest(a, b),
          NoteSort.unreadFirst => unread(a) - unread(b),
          NoteSort.readFirst => unread(b) - unread(a),
          NoteSort.titleAz => text(a, 'title').compareTo(text(b, 'title')),
          NoteSort.titleZa => text(b, 'title').compareTo(text(a, 'title')),
          NoteSort.type => text(a, 'type').compareTo(text(b, 'type')),
          NoteSort.amountHigh => amount(a, b, -1),
          NoteSort.amountLow => amount(a, b, 1),
        };

    out.sort((a, b) {
      final c = compare(a, b);
      return c != 0 ? c : newest(a, b);
    });
    return out;
  }
}
