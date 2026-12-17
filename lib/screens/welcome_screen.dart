import 'package:flutter/material.dart';
import '../config.dart';
import 'phone_screen.dart';

/// First screen: "new account" or "sign in", both with WhatsApp.
class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({super.key});

  void _open(BuildContext context, bool signup) {
    Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => PhoneScreen(mode: signup ? PhoneMode.signup : PhoneMode.login)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const SizedBox(height: 40),
            Center(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(28),
                child: Image.asset('assets/branding/icon.png', width: 120, height: 120),
              ),
            ),
            const SizedBox(height: 20),
            Text.rich(
              TextSpan(children: [
                const TextSpan(text: 'Caller'),
                TextSpan(text: 'Reveal', style: TextStyle(color: theme.colorScheme.primary)),
              ]),
              textAlign: TextAlign.center,
              textDirection: TextDirection.ltr,
              style: theme.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 8),
            const Text('قبل ما ترد.. اعرف مين', textAlign: TextAlign.center),
            const SizedBox(height: 48),
            FilledButton.icon(
              onPressed: () => _open(context, true),
              icon: const Icon(Icons.person_add),
              label: const Text('تسجيل جديد'),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () => _open(context, false),
              icon: const Icon(Icons.login),
              label: const Text('تسجيل الدخول'),
            ),
            const SizedBox(height: 32),
            Text(appVersionLabel,
                textAlign: TextAlign.center,
                textDirection: TextDirection.ltr,
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ],
        ),
      ),
    );
  }
}
