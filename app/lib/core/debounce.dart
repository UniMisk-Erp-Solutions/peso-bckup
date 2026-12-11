import 'dart:async';

/// Runs [action] once after a burst of calls. "Mark all read" sends one live
/// update per row, and reloading for each of them freezes the screen.
class Debouncer {
  Debouncer([this.wait = const Duration(milliseconds: 400)]);
  final Duration wait;
  Timer? _timer;

  void run(void Function() action) {
    _timer?.cancel();
    _timer = Timer(wait, action);
  }

  void cancel() => _timer?.cancel();
}
