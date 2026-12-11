import 'package:flutter/material.dart';

import '../../core/session.dart';
import '../../widgets/ui.dart';

class SplashScreen extends StatelessWidget {
  const SplashScreen({super.key});
  @override
  Widget build(BuildContext context) => const Scaffold(body: LoadingView());
}

class _Gate extends StatelessWidget {
  const _Gate(this.title, this.message, {this.retry = false});
  final String title;
  final String message;
  final bool retry;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(children: [
                const Icon(Icons.lock_outline, size: 48),
                const SizedBox(height: 12),
                Text(title, textAlign: TextAlign.center, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                Text(message, textAlign: TextAlign.center),
                const SizedBox(height: 20),
                if (retry) FilledButton(onPressed: session.load, child: const Text('Retry')),
                TextButton(onPressed: session.signOut, child: Text(t('nav:signOut'))),
              ]),
            ),
          ),
        ),
      );
}

class BlockedScreen extends StatelessWidget {
  const BlockedScreen({super.key});
  @override
  Widget build(BuildContext context) => _Gate(
        'Organization blocked',
        session.blockMessage ?? 'Access for your organization has been blocked. Please contact your administrator or PesoWise support.',
      );
}

class NotEmployeeScreen extends StatelessWidget {
  const NotEmployeeScreen({super.key});
  @override
  Widget build(BuildContext context) => session.loadError != null
      ? const _Gate('Could not load your account', 'Check your internet connection and try again.', retry: true)
      : const _Gate('Employee app', 'This app is for employees only. Please use the PesoWise website.');
}
