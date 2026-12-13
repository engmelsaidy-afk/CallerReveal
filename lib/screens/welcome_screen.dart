import 'package:flutter/material.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config.dart';
import 'phone_screen.dart';

/// First screen: new account, existing account, or Google.
class WelcomeScreen extends StatefulWidget {
  const WelcomeScreen({super.key});

  @override
  State<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _WelcomeScreenState extends State<WelcomeScreen> {
  bool _busy = false;
  String? _error;

  void _open(PhoneMode mode) {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => PhoneScreen(mode: mode)));
  }

  Future<void> _google() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final google = GoogleSignIn(serverClientId: googleWebClientId);
      final account = await google.signIn();
      if (account == null) return; // cancelled
      final tokens = await account.authentication;
      final idToken = tokens.idToken;
      if (idToken == null) {
        setState(() => _error = 'جوجل ما رجّعش بيانات الدخول. جرّب تاني.');
        return;
      }
      await Supabase.instance.client.auth.signInWithIdToken(
        provider: OAuthProvider.google,
        idToken: idToken,
        accessToken: tokens.accessToken,
      );
      // AuthGate takes over: asks for the phone once if this Google account has none.
    } on AuthException catch (e) {
      setState(() => _error = 'الدخول بجوجل فشل: ${e.message}');
    } catch (e) {
      setState(() => _error = 'الدخول بجوجل فشل. اتأكد إن الإنترنت شغال وجرّب تاني.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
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
            Text('CallerReveal',
                textAlign: TextAlign.center, style: theme.textTheme.headlineMedium),
            const SizedBox(height: 8),
            const Text('اعرف مين بيتصل بيك، واتحمى من السبام', textAlign: TextAlign.center),
            const SizedBox(height: 40),
            FilledButton.icon(
              onPressed: _busy ? null : () => _open(PhoneMode.signup),
              icon: const Icon(Icons.person_add),
              label: const Text('تسجيل جديد'),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _busy ? null : () => _open(PhoneMode.login),
              icon: const Icon(Icons.login),
              label: const Text('عندي حساب'),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _busy ? null : _google,
              icon: _busy
                  ? const SizedBox(
                      height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('G',
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
              label: const Text('الدخول بحساب جوجل'),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: theme.colorScheme.error)),
            ],
            const SizedBox(height: 24),
            Text(
              'مش بنرفع جهات الاتصال بتاعتك.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
