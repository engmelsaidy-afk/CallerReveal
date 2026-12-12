import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../phone_utils.dart';

/// Step 1: enter phone number. Step 2: enter the code sent to it.
class PhoneScreen extends StatefulWidget {
  const PhoneScreen({super.key});

  @override
  State<PhoneScreen> createState() => _PhoneScreenState();
}

class _PhoneScreenState extends State<PhoneScreen> {
  final _phone = TextEditingController();
  final _code = TextEditingController();
  String? _e164; // set once the code has been sent
  bool _busy = false;
  String? _error;

  final _auth = Supabase.instance.client.auth;

  @override
  void dispose() {
    _phone.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _sendCode() async {
    final e164 = toE164(_phone.text);
    if (e164 == null) {
      setState(() => _error = 'اكتب رقم موبايل صحيح، مثلًا 01001234567');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _auth.signInWithOtp(phone: e164);
      setState(() => _e164 = e164);
    } on AuthException catch (e) {
      setState(() => _error = _authMessage(e));
    } catch (_) {
      setState(() => _error = 'مفيش اتصال بالإنترنت.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _verify() async {
    final code = _code.text.trim();
    if (code.length != 6) {
      setState(() => _error = 'الكود 6 أرقام');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _auth.verifyOTP(phone: _e164!, token: code, type: OtpType.sms);
      // AuthGate moves on by itself once the session exists.
    } on AuthException catch (e) {
      setState(() => _error = _authMessage(e));
    } catch (_) {
      setState(() => _error = 'مفيش اتصال بالإنترنت.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _authMessage(AuthException e) {
    final m = e.message.toLowerCase();
    if (m.contains('expired') || m.contains('invalid')) return 'الكود غلط أو انتهت صلاحيته.';
    if (m.contains('rate') || m.contains('seconds')) return 'استنى شوية وجرّب تاني.';
    if (m.contains('provider') || m.contains('disabled')) {
      return 'تسجيل الدخول بالموبايل مش متفعّل لسه في Supabase.';
    }
    return 'حصل خطأ: ${e.message}';
  }

  @override
  Widget build(BuildContext context) {
    final codeStep = _e164 != null;
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const SizedBox(height: 48),
            Icon(Icons.verified_user, size: 64, color: Theme.of(context).colorScheme.primary),
            const SizedBox(height: 16),
            Text('CallerReveal',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineMedium),
            const SizedBox(height: 8),
            Text(
              codeStep
                  ? 'اكتب الكود اللي وصلك على ${ltr(displayNumber(_e164!))}'
                  : 'اعرف مين بيتصل بيك، واتحمى من السبام',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 32),
            if (!codeStep)
              TextField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(
                  labelText: 'رقم الموبايل',
                  hintText: '01001234567',
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.phone),
                ),
                onSubmitted: (_) => _sendCode(),
              )
            else
              TextField(
                controller: _code,
                keyboardType: TextInputType.number,
                textDirection: TextDirection.ltr,
                textAlign: TextAlign.center,
                maxLength: 6,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                style: const TextStyle(fontSize: 24, letterSpacing: 8),
                decoration: const InputDecoration(
                  labelText: 'الكود',
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (_) => _verify(),
              ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
            const SizedBox(height: 24),
            FilledButton(
              onPressed: _busy ? null : (codeStep ? _verify : _sendCode),
              child: _busy
                  ? const SizedBox(
                      height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(codeStep ? 'تأكيد' : 'ابعت الكود'),
            ),
            if (codeStep)
              TextButton(
                onPressed: _busy
                    ? null
                    : () => setState(() {
                          _e164 = null;
                          _code.clear();
                          _error = null;
                        }),
                child: const Text('غيّر الرقم'),
              ),
            const SizedBox(height: 24),
            Text(
              'بتسجيلك، رقمك هيتسجل باسمك اللي هتختاره. مش بنرفع جهات الاتصال بتاعتك.',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
