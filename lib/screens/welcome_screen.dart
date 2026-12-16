import 'package:flutter/material.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../api.dart';
import '../config.dart';
import '../logger.dart';
import 'phone_screen.dart';

/// First screen: two choices only, "new account" and "sign in".
class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({super.key});

  void _open(BuildContext context, bool signup) {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => AuthChoiceScreen(signup: signup)));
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

/// Second screen: Google or WhatsApp, for a new account or for signing in.
class AuthChoiceScreen extends StatefulWidget {
  const AuthChoiceScreen({super.key, required this.signup});

  final bool signup;

  @override
  State<AuthChoiceScreen> createState() => _AuthChoiceScreenState();
}

class _AuthChoiceScreenState extends State<AuthChoiceScreen> {
  bool _busy = false;
  String? _error;

  final _auth = Supabase.instance.client.auth;

  void _whatsapp() {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => PhoneScreen(mode: widget.signup ? PhoneMode.signup : PhoneMode.login),
    ));
  }

  Future<void> _google() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final google = GoogleSignIn(serverClientId: googleWebClientId);
    try {
      await google.signOut(); // always show the account chooser
      final account = await google.signIn();
      if (account == null) return; // cancelled
      final tokens = await account.authentication;
      final idToken = tokens.idToken;
      if (idToken == null) {
        setState(() => _error = 'جوجل ما رجّعش بيانات الدخول. جرّب تاني.');
        return;
      }
      final res = await _auth.signInWithIdToken(
        provider: OAuthProvider.google,
        idToken: idToken,
        accessToken: tokens.accessToken,
      );
      final hasPhone = (res.user?.phone ?? '').isNotEmpty;
      Log.add('google ${widget.signup ? 'signup' : 'login'} hasPhone=$hasPhone');

      if (!widget.signup && !hasPhone) {
        // Sign in with an email that isn't linked to any account: don't create an empty one.
        await Api.discardEmpty().catchError((_) => <String, dynamic>{});
        await _auth.signOut();
        await google.signOut();
        setState(() => _error = 'مفيش حساب مربوط بالإيميل ده.\n'
            'سجّل حساب جديد، أو ادخل بواتساب واربط جوجل من صفحة "حسابي".');
        return;
      }
      if (widget.signup && hasPhone) AuthNotice.fromSignup = true;
      // AuthGate takes over: home, or (new Google account) confirm the phone once.
      if (mounted) Navigator.of(context).popUntil((r) => r.isFirst);
    } on AuthException catch (e) {
      Log.add('google error ${e.message}');
      setState(() => _error = 'الدخول بجوجل فشل: ${e.message}');
    } catch (e) {
      Log.add('google error $e');
      setState(() => _error = 'الدخول بجوجل فشل. اتأكد إن الإنترنت شغال وجرّب تاني.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(widget.signup ? 'تسجيل جديد' : 'تسجيل الدخول')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const SizedBox(height: 24),
            Text(widget.signup ? 'سجّل بـ:' : 'ادخل بـ:', style: theme.textTheme.titleMedium),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: _busy ? null : _google,
              icon: _busy
                  ? const SizedBox(
                      height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('G', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
              label: const Text('حساب جوجل'),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _busy ? null : _whatsapp,
              icon: const Icon(Icons.chat, color: Color(0xFF25D366)),
              label: const Text('واتساب (كود على رقمك)'),
            ),
            if (_error != null) ...[
              const SizedBox(height: 16),
              Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: theme.colorScheme.error)),
            ],
            const SizedBox(height: 24),
            Text(
              widget.signup
                  ? 'لو سجّلت بجوجل، هنأكد رقمك مرة واحدة بس، وبعد كده تدخل بجوجل على طول.'
                  : 'لو إنت مسجّل بواتساب، تقدر تربط جوجل من صفحة "حسابي" وتدخل بيه بعد كده.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
