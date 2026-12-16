import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:google_sign_in/google_sign_in.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../config.dart';
import '../logger.dart';
import '../phone_utils.dart';

/// Why the phone screen is open.
enum PhoneMode {
  /// New account: send a code, create the account.
  signup,

  /// "I already have an account": send a code only if the number is registered.
  login,

  /// Signed in with Google but no phone yet: confirm the number once.
  /// After this, Google sign-in alone is enough (no code).
  linkGoogle,
}

/// Set when a "new account" sign-up turns out to be an existing number,
/// so the home screen can say so once.
class AuthNotice {
  static bool fromSignup = false;
}

/// Step 1: enter phone number. Step 2: send a short code from WhatsApp to our number
/// (the server sees the message came from that phone). SMS codes stay only in test
/// builds, for the test numbers.
class PhoneScreen extends StatefulWidget {
  const PhoneScreen({super.key, required this.mode});

  final PhoneMode mode;

  @override
  State<PhoneScreen> createState() => _PhoneScreenState();
}

class _PhoneScreenState extends State<PhoneScreen> with WidgetsBindingObserver {
  final _phone = TextEditingController();
  final _code = TextEditingController();
  final _codeFocus = FocusNode();
  String? _e164; // set once the code has been sent
  bool _busy = false;
  String? _error;

  // Wait before a new code can be asked for (Supabase also enforces this).
  static const _resendSeconds = 60;
  int _wait = 0;
  Timer? _timer;

  final _auth = Supabase.instance.client.auth;

  // WhatsApp verification in progress.
  String? _waId, _waNonce, _waLink, _waMessage;
  String? _waE164;
  DateTime? _waUntil;
  Timer? _poll;
  bool _taking = false;
  bool _sms = false; // test builds only: old SMS code

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back from WhatsApp: check right away.
    if (state == AppLifecycleState.resumed && _waId != null) _take();
  }

  String _newNonce() {
    final r = Random.secure();
    return List.generate(32, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  String get _waMode => switch (widget.mode) {
        PhoneMode.signup => 'signup',
        PhoneMode.login => 'login',
        PhoneMode.linkGoogle => 'link',
      };

  Future<void> _startWhatsApp() async {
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
      final nonce = _newNonce();
      final r = await Api.waStart(e164, _waMode, nonce);
      final number = '${r['wa_number']}'.replaceAll(RegExp(r'\D'), '');
      final message = '${r['message']}';
      setState(() {
        _waId = '${r['id']}';
        _waNonce = nonce;
        _waE164 = e164;
        _waMessage = message;
        _waLink = 'https://wa.me/$number?text=${Uri.encodeComponent(message)}';
        _waUntil = DateTime.now().add(Duration(minutes: (r['minutes'] as num?)?.toInt() ?? 10));
      });
      Log.add('wa start (${widget.mode.name})');
      _poll?.cancel();
      _poll = Timer.periodic(const Duration(seconds: 3), (_) => _take());
      await _openWhatsApp();
    } on ApiError catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openWhatsApp() async {
    final link = _waLink;
    if (link == null) return;
    final ok = await launchUrl(Uri.parse(link), mode: LaunchMode.externalApplication)
        .catchError((_) => false);
    if (!ok && mounted) {
      setState(() => _error = 'مقدرناش نفتح واتساب. التسجيل حاليًا بواتساب بس.');
    }
  }

  void _stopWhatsApp() {
    _poll?.cancel();
    setState(() {
      _waId = _waNonce = _waLink = _waMessage = _waE164 = null;
      _waUntil = null;
      _error = null;
    });
  }

  Future<void> _take() async {
    final id = _waId, nonce = _waNonce, e164 = _waE164;
    if (id == null || nonce == null || e164 == null || _taking) return;
    _taking = true;
    try {
      final r = await Api.waTake(id, nonce, e164);
      final status = r['status'];
      if (status == 'pending') {
        if (_waUntil != null && DateTime.now().isAfter(_waUntil!)) {
          _poll?.cancel();
          if (mounted) setState(() => _error = 'الوقت خلص. ابدأ تاني.');
        }
        return;
      }
      _poll?.cancel();
      if (status != 'verified') {
        if (mounted) setState(() => _error = 'الوقت خلص. ابدأ تاني.');
        return;
      }
      Log.add('wa verified (${widget.mode.name})');
      if (r['linked'] == true) {
        await _auth.refreshSession();
      } else {
        await _auth.signInWithPassword(phone: '${r['phone']}', password: '${r['password']}');
        if (widget.mode == PhoneMode.signup) AuthNotice.fromSignup = true;
      }
      if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
    } on ApiError catch (e) {
      // Network blips (e.g. while WhatsApp was in front) or a busy server: just try again.
      if (e.code == 'network' || e.code == 'server_error') return;
      _poll?.cancel();
      if (mounted) setState(() => _error = e.message);
    } on AuthException catch (e) {
      _poll?.cancel();
      if (mounted) setState(() => _error = _authMessage(e));
    } catch (_) {
      // keep polling
    } finally {
      _taking = false;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    _timer?.cancel();
    _codeFocus.dispose();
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
      switch (widget.mode) {
        case PhoneMode.signup:
          await _auth.signInWithOtp(phone: e164);
        case PhoneMode.login:
          await _auth.signInWithOtp(phone: e164, shouldCreateUser: false);
        case PhoneMode.linkGoogle:
          await _auth.updateUser(UserAttributes(phone: e164));
      }
      setState(() {
        _e164 = e164;
        _code.clear();
      });
      _startTimer();
      // Put the cursor in the code box so typing goes straight into it.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _codeFocus.requestFocus();
      });
    } on AuthException catch (e) {
      setState(() => _error = _authMessage(e));
    } catch (_) {
      setState(() => _error = 'مفيش اتصال بالإنترنت.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Google sign-up stopped before the phone was confirmed: drop the empty account.
  Future<void> _leaveGoogleSignup() async {
    try {
      await Api.discardEmpty();
    } catch (_) {}
    try {
      await GoogleSignIn().signOut();
    } catch (_) {}
    await _auth.signOut();
  }

  void _startTimer() {
    _timer?.cancel();
    setState(() => _wait = _resendSeconds);
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      setState(() => _wait--);
      if (_wait <= 0) t.cancel();
    });
  }

  Future<void> _resend() async {
    final e164 = _e164;
    if (e164 == null) return;
    _phone.text = e164;
    await _sendCode();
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
      await _auth.verifyOTP(
        phone: _e164!,
        token: code,
        type: widget.mode == PhoneMode.linkGoogle ? OtpType.phoneChange : OtpType.sms,
      );
      if (widget.mode == PhoneMode.signup) AuthNotice.fromSignup = true;
      Log.add('code ok (${widget.mode.name})');
      // Back to the first screen; AuthGate moves on once the session exists.
      if (mounted) Navigator.of(context).popUntil((r) => r.isFirst);
    } on AuthException catch (e) {
      setState(() => _error = _authMessage(e));
    } catch (_) {
      setState(() => _error = 'مفيش اتصال بالإنترنت.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _authMessage(AuthException e) {
    final m = '${e.code ?? ''} ${e.message} ${e.statusCode ?? ''}'.toLowerCase();
    if (m.contains('otp_daily_limit') || m.contains('429') || m.contains('hook')) {
      return 'وصلت للحد المسموح من الأكواد النهارده. جرّب بكرة.';
    }
    if (m.contains('signup') || m.contains('not found') || m.contains('otp_disabled')) {
      return 'مفيش حساب بالرقم ده. ارجع واختار "تسجيل جديد".';
    }
    Log.add('auth error ${e.code ?? ''} ${e.message}');
    if (m.contains('phone_exists') || m.contains('already') || m.contains('registered')) {
      return 'الرقم ده عليه حساب بالفعل.\n'
          'دوس "خروج"، وادخل من "تسجيل الدخول" بواتساب، وبعدين اربط جوجل من صفحة "حسابي".';
    }
    if (m.contains('expired') || m.contains('invalid')) return 'الكود غلط أو انتهت صلاحيته.';
    if (m.contains('rate') || m.contains('seconds')) return 'استنى شوية وجرّب تاني.';
    if (m.contains('provider') || m.contains('disabled')) {
      return 'تسجيل الدخول بالموبايل مش متفعّل لسه.';
    }
    return 'حصل خطأ: ${e.message}';
  }

  String get _title => switch (widget.mode) {
        PhoneMode.signup => 'حساب جديد',
        PhoneMode.login => 'تسجيل الدخول',
        PhoneMode.linkGoogle => 'أكّد رقم موبايلك',
      };

  Widget _whatsAppBody(BuildContext context) {
    final waiting = _waId != null;
    final linking = widget.mode == PhoneMode.linkGoogle;
    final errorColor = Theme.of(context).colorScheme.error;
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const SizedBox(height: 16),
        Text(
          waiting
              ? 'هيتفتح واتساب برسالة جاهزة. دوس "إرسال" من غير ما تغيّر حاجة، وارجع هنا.'
              : linking
                  ? 'مرة واحدة بس: أكّد رقمك بواتساب علشان يتربط بحساب جوجل.'
                  : 'اكتب رقم موبايلك اللي عليه واتساب، وهتأكده برسالة واتساب واحدة. مجاني.',
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),
        if (!waiting)
          TextField(
            controller: _phone,
            keyboardType: TextInputType.phone,
            textDirection: TextDirection.ltr,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: 'رقم الموبايل',
              hintText: '01001234567',
              border: OutlineInputBorder(),
              prefixIcon: Icon(Icons.phone),
            ),
            onSubmitted: (_) => _startWhatsApp(),
          )
        else ...[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Text('الرسالة:', style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(height: 4),
                  SelectableText(ltr(_waMessage ?? ''),
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  Text('من رقمك ${ltr(displayNumber(_waE164 ?? ''))}',
                      style: Theme.of(context).textTheme.bodySmall),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          if (_error == null)
            const Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox(height: 16, width: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                SizedBox(width: 8),
                Text('مستنيين رسالتك...'),
              ],
            ),
        ],
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(_error!, style: TextStyle(color: errorColor)),
        ],
        const SizedBox(height: 24),
        FilledButton.icon(
          onPressed: _busy ? null : (waiting ? _openWhatsApp : _startWhatsApp),
          icon: _busy
              ? const SizedBox(
                  height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.chat),
          label: Text(waiting ? 'افتح واتساب تاني' : 'أكّد بواتساب'),
          style: FilledButton.styleFrom(backgroundColor: const Color(0xFF25D366), foregroundColor: const Color(0xFF06331A)),
        ),
        if (waiting)
          TextButton(onPressed: _busy ? null : _stopWhatsApp, child: const Text('غيّر الرقم / ابدأ تاني')),
        const SizedBox(height: 24),
        Text(
          'التسجيل حاليًا بواتساب بس. الرسالة مجانية ومش هنبعتلك حاجة على واتساب.',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        if (appIsTest)
          TextButton(
            onPressed: () => setState(() {
              _sms = true;
              _error = null;
            }),
            child: const Text('كود SMS (أرقام التجربة بس)'),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final codeStep = _e164 != null;
    final linking = widget.mode == PhoneMode.linkGoogle;
    return Scaffold(
      appBar: AppBar(
        title: Text(_title),
        actions: [
          if (linking)
            TextButton(onPressed: _leaveGoogleSignup, child: const Text('خروج')),
        ],
      ),
      body: SafeArea(
        child: !_sms ? _whatsAppBody(context) : ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const SizedBox(height: 16),
            Text(
              codeStep
                  ? 'اكتب الكود اللي وصلك على ${ltr(displayNumber(_e164!))}'
                  : linking
                      ? 'مرة واحدة بس: أكّد رقمك علشان يتربط بحساب جوجل. بعد كده هتدخل بجوجل على طول من غير كود.'
                      : 'اكتب رقم موبايلك وهنبعتلك كود.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            if (!codeStep)
              TextField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                textDirection: TextDirection.ltr,
                autofocus: true,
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
                focusNode: _codeFocus,
                keyboardType: TextInputType.number,
                textDirection: TextDirection.ltr,
                textAlign: TextAlign.center,
                maxLength: 6,
                autofocus: true,
                autofillHints: const [AutofillHints.oneTimeCode],
                onChanged: (v) {
                  if (v.length == 6 && !_busy) _verify();
                },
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
            if (codeStep) ...[
              const SizedBox(height: 8),
              _wait > 0
                  ? Text(
                      'ممكن تطلب كود جديد بعد ${ltr('${_wait ~/ 60}:${(_wait % 60).toString().padLeft(2, '0')}')}',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall,
                    )
                  : TextButton(
                      onPressed: _busy ? null : _resend,
                      child: const Text('ابعت كود جديد'),
                    ),
            ],
            if (codeStep)
              TextButton(
                onPressed: _busy
                    ? null
                    : () => setState(() {
                          _e164 = null;
                          _code.clear();
                          _error = null;
                          _timer?.cancel();
                          _wait = 0;
                        }),
                child: const Text('غيّر الرقم'),
              ),
            const SizedBox(height: 24),
            Text(
              'رقمك هيتسجل باسمك اللي هتختاره.',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
