import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../core/env.dart';

/// Cloudflare Turnstile in a small web view (it has no native widget).
/// [onToken] gets the token, or '' when it expires. Give it a new key to reset.
class TurnstileBox extends StatefulWidget {
  const TurnstileBox({super.key, required this.onToken});
  final ValueChanged<String> onToken;

  static bool get enabled => Env.turnstileSiteKey.isNotEmpty;

  @override
  State<TurnstileBox> createState() => _TurnstileBoxState();
}

class _TurnstileBoxState extends State<TurnstileBox> {
  late final WebViewController _controller;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.white)
      ..addJavaScriptChannel('Captcha', onMessageReceived: (m) {
        if (!mounted) return;
        if (m.message.startsWith('error:')) {
          debugPrint('Turnstile ${m.message}');
          widget.onToken('');
        } else {
          widget.onToken(m.message);
        }
      })
      ..loadHtmlString(_html, baseUrl: Env.turnstileOrigin);
  }

  static const _html = '''
<!DOCTYPE html>
<html><head><meta name="viewport" content="width=device-width, initial-scale=1">
<style>body{margin:0;display:flex;justify-content:center;background:#fff}</style>
<script src="https://challenges.cloudflare.com/turnstile/v0/api.js?onload=ready&render=explicit" async defer></script>
<script>
function ready() {
  turnstile.render('#box', {
    sitekey: '${Env.turnstileSiteKey}',
    size: window.innerWidth < 300 ? 'compact' : 'flexible',
    theme: 'light',
    callback: function (t) { Captcha.postMessage(t); },
    'expired-callback': function () { Captcha.postMessage(''); },
    'error-callback': function (c) { Captcha.postMessage('error:' + c); }
  });
}
</script></head><body><div id="box" style="width:100%"></div></body></html>
''';

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, box) => SizedBox(height: box.maxWidth < 300 ? 145 : 75, child: WebViewWidget(controller: _controller)),
      );
}
