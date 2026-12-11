import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/db.dart';
import '../../core/env.dart';
import '../../core/theme.dart';
import '../../core/session.dart';

const _noticeVersion = 'user_activity_notice_v1';
bool _acknowledged = false;

bool get _enabled => session.hasFlag('user_activity_insights') && session.organizationId != null;

/// Blocking "I understand" notice, as on the website.
Future<void> ensureActivityNotice(BuildContext context) async {
  if (!_enabled) return;
  try {
    final done = await db.rpc('has_acknowledged_user_activity_notice', params: {'p_notice_version': _noticeVersion});
    if (done == true) {
      _acknowledged = true;
      return;
    }
  } catch (_) {
    // The website keeps showing the notice when the check fails.
  }
  if (!context.mounted) return;
  var saving = false, failed = false;
  final small = TextStyle(fontSize: 12, color: AppColors.mutedForeground);
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => PopScope(
      canPop: false,
      child: StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: Row(children: [
            Icon(Icons.visibility_outlined, size: 20, color: AppColors.primary),
            SizedBox(width: 8),
            Expanded(child: Text('Activity Insights is enabled', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600))),
          ]),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Your organization has enabled User Activity Insights in PesoWise.'),
              const SizedBox(height: 12),
              const Text('PesoWise records limited in-app activity data such as session start time, last seen time, '
                  'visible app usage time, session count, and number of expenses submitted per day.'),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: AppColors.success.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(8)),
                child: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('WHAT PESOWISE DOES NOT TRACK', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                  SizedBox(height: 6),
                  Text('Keystrokes · Screenshots · Screen recording · Mouse movement · Websites · Other browser tabs · '
                      'Other apps · Location · Camera · Microphone · Any activity outside PesoWise', style: TextStyle(fontSize: 12)),
                ]),
              ),
              const SizedBox(height: 12),
              const Text('This information is visible only to authorized organization admins and is used for workflow '
                  'visibility, attendance/activity review, expense operations, and administrative reporting.'),
              const SizedBox(height: 12),
              Text("Retention: Activity data is kept according to your organization's configured retention policy.", style: small),
              const SizedBox(height: 12),
              Text("For access, correction, or deletion requests, contact your organization admin or support according to your organization's policy.", style: small),
              if (failed) ...[
                const SizedBox(height: 12),
                Text('Could not save acknowledgement. Please refresh and try again.', style: TextStyle(fontSize: 12, color: AppColors.destructive)),
              ],
              const SizedBox(height: 12),
              Text('By continuing, you acknowledge that this activity notice has been shown to you. See the full Activity Insights Notice and Privacy Policy.', style: small),
              Wrap(children: [
                _link('Activity Insights Notice', '/legal/activity-insights'),
                _link('Privacy Policy', '/privacy'),
              ]),
            ]),
          ),
          actions: [
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: saving
                    ? null
                    : () async {
                        setState(() {
                          saving = true;
                          failed = false;
                        });
                        try {
                          await db.rpc('acknowledge_user_activity_notice', params: {'p_notice_version': _noticeVersion});
                          _acknowledged = true;
                          if (ctx.mounted) Navigator.pop(ctx);
                        } catch (e) {
                          debugPrint('Activity notice: $e');
                          if (ctx.mounted) {
                            setState(() {
                              saving = false;
                              failed = true;
                            });
                          }
                        }
                      },
                child: Text(saving ? 'Saving…' : 'I understand'),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// The website's own legal pages, opened in the browser.
Widget _link(String label, String path) => TextButton(
      onPressed: () => launchUrl(Uri.parse(Env.turnstileOrigin).resolve(path), mode: LaunchMode.externalApplication),
      child: Text(label, style: const TextStyle(fontSize: 12)),
    );

/// Sends a heartbeat each minute while the app is in front.
class ActivityTracker extends StatefulWidget {
  const ActivityTracker({super.key, required this.child});
  final Widget child;
  @override
  State<ActivityTracker> createState() => _ActivityTrackerState();
}

class _ActivityTrackerState extends State<ActivityTracker> with WidgetsBindingObserver {
  Timer? _timer;
  String? _sessionId;
  DateTime? _since;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _since = DateTime.now();
    _timer = Timer.periodic(const Duration(seconds: 60), (_) => _beat());
  }

  Future<void> _beat() async {
    if (!_enabled || !_acknowledged) return;
    try {
      _sessionId ??= await db.rpc('start_user_activity_session', params: {'p_user_agent': 'PesoWise Android app'}) as String?;
      final since = _since;
      if (_sessionId == null || since == null) return;
      final seconds = DateTime.now().difference(since).inSeconds;
      _since = DateTime.now();
      if (seconds <= 0) return;
      await db.rpc('record_user_activity_heartbeat', params: {'p_session_id': _sessionId, 'p_visible_seconds': seconds});
    } catch (e) {
      debugPrint('Activity heartbeat: $e');
    }
  }

  void _end() {
    final id = _sessionId;
    _sessionId = null;
    if (id != null) db.rpc('end_user_activity_session', params: {'p_session_id': id}).then((_) {}, onError: (_) {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _since = DateTime.now();
    } else if (state == AppLifecycleState.paused) {
      _since = null;
      _end();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _end();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
