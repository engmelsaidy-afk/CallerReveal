import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../api.dart';
import '../brand.dart';
import '../config.dart';
import '../logger.dart';
import '../native.dart';
import 'caller_id_screen.dart';
import 'invite_screen.dart';
import 'log_screen.dart';
import 'name_screen.dart';
import '../phone_utils.dart';

/// My account, in sections: account, subscription and points, caller ID and privacy,
/// look (dark / light), help. The app version is at the bottom.
class AccountScreen extends StatefulWidget {
  const AccountScreen({super.key, required this.me, this.onChanged});

  final Map<String, dynamic> me;
  final VoidCallback? onChanged;

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  late String? _photo = widget.me['photo_url'] as String?;
  late String _photoStatus = widget.me['photo_status'] as String? ?? 'none';
  late bool _private = widget.me['private_search'] == true;
  late String _name = widget.me['display_name'] as String? ?? '';
  bool _busy = false;

  // The account has an email only after Google is linked (phone accounts have an empty email "").
  String? get _email {
    final e = Supabase.instance.client.auth.currentUser?.email ?? '';
    return e.isNotEmpty ? e : null;
  }

  Future<void> _linkGoogle() async {
    setState(() => _busy = true);
    try {
      final google = GoogleSignIn(serverClientId: googleWebClientId);
      await google.signOut();
      final account = await google.signIn();
      if (account == null) return;
      final idToken = (await account.authentication).idToken;
      if (idToken == null) {
        _snack('جوجل ما رجّعش بيانات الحساب. جرّب تاني.');
        return;
      }
      await Api.linkGoogle(idToken);
      await Supabase.instance.client.auth.refreshSession();
      Log.add('google linked');
      _snack('تمام! من دلوقتي تقدر تدخل بجوجل على طول.');
      if (mounted) setState(() {});
    } on ApiError catch (e) {
      _snack(e.message);
    } catch (e) {
      Log.add('link google error $e');
      _snack('الربط فشل. جرّب تاني.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool get _canPrivate =>
      ((widget.me['pro_features'] as List?) ?? const []).contains('private_search');

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _pick(ImageSource source) async {
    final file = await ImagePicker().pickImage(
      source: source,
      maxWidth: 512,
      maxHeight: 512,
      imageQuality: 80,
      preferredCameraDevice: CameraDevice.front,
    );
    if (file == null) return;
    setState(() => _busy = true);
    try {
      final bytes = await file.readAsBytes();
      final res = await Api.setPhoto(base64Encode(bytes));
      setState(() {
        _photo = res['photo_url'] as String?;
        _photoStatus = 'visible';
      });
      _snack('الصورة اتحفظت.');
    } on ApiError catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('مقدرناش نقرأ الصورة.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove() async {
    setState(() => _busy = true);
    try {
      await Api.removePhoto();
      setState(() {
        _photo = null;
        _photoStatus = 'none';
      });
    } on ApiError catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _choosePhoto() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library),
              title: const Text('اختار من الصور'),
              onTap: () => Navigator.pop(ctx, 'gallery'),
            ),
            ListTile(
              leading: const Icon(Icons.photo_camera),
              title: const Text('صوّر دلوقتي'),
              onTap: () => Navigator.pop(ctx, 'camera'),
            ),
            if (_photo != null || _photoStatus == 'hidden')
              ListTile(
                leading: const Icon(Icons.delete_outline),
                title: const Text('شيل الصورة'),
                onTap: () => Navigator.pop(ctx, 'remove'),
              ),
          ],
        ),
      ),
    );
    switch (choice) {
      case 'gallery':
        await _pick(ImageSource.gallery);
      case 'camera':
        await _pick(ImageSource.camera);
      case 'remove':
        await _remove();
    }
  }

  Future<void> _setPrivate(bool on) async {
    setState(() => _busy = true);
    try {
      await Api.setPrivateSearch(on);
      setState(() => _private = on);
    } on ApiError catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _editName() {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (ctx) => NameScreen(
        current: _name,
        onDone: () async {
          Navigator.of(ctx).pop();
          try {
            final me = await Api.me();
            if (mounted) setState(() => _name = me['display_name'] as String? ?? _name);
          } catch (_) {}
        },
      ),
    ));
  }

  Future<void> _signOut() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تسجيل الخروج؟'),
        content: const Text('تمييز المتصل هيقف على الموبايل ده لحد ما تدخل تاني.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('لأ')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('اخرج')),
        ],
      ),
    );
    if (ok != true) return;
    await NativeCallerId.clear();
    try {
      await GoogleSignIn().signOut();
    } catch (_) {}
    await Supabase.instance.client.auth.signOut();
  }

  Future<void> _chooseTheme() async {
    final v = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ValueListenableBuilder<String>(
          valueListenable: AppTheme.choice,
          builder: (ctx, current, _) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (value, label) in const [
                ('server', 'تلقائي (حسب إعداد التطبيق)'),
                ('dark', 'داكن'),
                ('light', 'فاتح'),
                ('system', 'زي إعداد الموبايل'),
              ])
                ListTile(
                  title: Text(label),
                  trailing: current == value ? const Icon(Icons.check) : null,
                  onTap: () => Navigator.pop(ctx, value),
                ),
            ],
          ),
        ),
      ),
    );
    if (v != null) await AppTheme.choose(v);
  }

  static const _themeNames = {
    'server': 'تلقائي',
    'dark': 'داكن',
    'light': 'فاتح',
    'system': 'زي الموبايل',
  };

  Widget _section(String title, List<Widget> rows) {
    final b = Brand.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 18, 6, 6),
          child: Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: b.muted)),
        ),
        Card(
          margin: EdgeInsets.zero,
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              for (var i = 0; i < rows.length; i++) ...[
                if (i > 0) Divider(height: 1, color: b.border),
                rows[i],
              ],
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final b = Brand.of(context);
    final theme = Theme.of(context);
    final points = (widget.me['points'] as num?)?.toInt() ?? 0;
    final isPro = widget.me['pro_plan'] != null;
    final referral = widget.me['referral'] is Map ? widget.me['referral'] as Map : null;
    return Scaffold(
      appBar: AppBar(title: const Text('حسابي')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 16, 16, 24 + MediaQuery.of(context).viewPadding.bottom),
        children: [
          // Me: photo, name, phone, points
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  GestureDetector(
                    onTap: _busy ? null : _choosePhoto,
                    child: Stack(
                      children: [
                        CircleAvatar(
                          radius: 32,
                          backgroundColor: b.blueSoft,
                          backgroundImage: _photo != null ? NetworkImage(_photo!) : null,
                          child: _photo == null ? Icon(Icons.person, size: 32, color: b.accent) : null,
                        ),
                        Positioned(
                          bottom: 0,
                          left: 0,
                          child: CircleAvatar(
                            radius: 12,
                            backgroundColor: b.accent,
                            child: _busy
                                ? SizedBox(
                                    width: 12, height: 12,
                                    child: CircularProgressIndicator(strokeWidth: 2, color: b.onAccent))
                                : Icon(Icons.camera_alt, size: 14, color: b.onAccent),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Flexible(
                            child: Text(_name,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                          ),
                          if (isPro) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
                              decoration: BoxDecoration(color: b.accent, borderRadius: BorderRadius.circular(999)),
                              child: Text('PRO',
                                  style: TextStyle(color: b.onAccent, fontSize: 11, fontWeight: FontWeight.w800)),
                            ),
                          ],
                        ]),
                        Text(
                          ltr(displayNumber('+${Supabase.instance.client.auth.currentUser?.phone ?? ''}')),
                          style: TextStyle(color: b.muted),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(color: b.greenSoft, borderRadius: BorderRadius.circular(14)),
                    child: Column(children: [
                      Text('$points',
                          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: b.green, height: 1.2)),
                      Text('نقطة', style: TextStyle(fontSize: 11, color: b.onGreenSoft)),
                    ]),
                  ),
                ],
              ),
            ),
          ),
          if (_photoStatus == 'hidden')
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('صورتك اتخفت بسبب بلاغات من مستخدمين. اختار صورة تانية مناسبة.',
                  style: TextStyle(color: b.red, fontSize: 13)),
            ),

          _section('الحساب', [
            ListTile(
              leading: const Icon(Icons.badge_outlined),
              title: const Text('اسمك اللي بيظهر للناس'),
              subtitle: Text(_name),
              trailing: const Icon(Icons.chevron_left),
              onTap: _editName,
            ),
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('صورتك'),
              subtitle: const Text('بتظهر للناس لما يدوّروا على رقمك'),
              trailing: const Icon(Icons.chevron_left),
              onTap: _busy ? null : _choosePhoto,
            ),
            ListTile(
              leading: Text('G', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 22, color: b.accent)),
              title: Text(_email == null ? 'اربط حساب جوجل' : 'حساب جوجل'),
              subtitle: Text(_email ?? 'علشان تقدر تدخل بجوجل',
                  textDirection: _email == null ? null : TextDirection.ltr),
              trailing: _email == null
                  ? Icon(Icons.chevron_left, color: b.muted)
                  : Text('مربوط ✓', style: TextStyle(color: b.green, fontWeight: FontWeight.w700)),
              onTap: _busy || _email != null ? null : _linkGoogle,
            ),
          ]),

          _section('الاشتراك والنقاط', [
            if (referral != null)
              ListTile(
                leading: const Icon(Icons.group_add_outlined),
                title: const Text('ادعي أصحابك'),
                subtitle: Text('${referral['joined'] ?? 0} صديق اشترك'),
                trailing: const Icon(Icons.chevron_left),
                onTap: () async {
                  await Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => InviteScreen(
                      referral: Map<String, dynamic>.from(referral),
                      canEnterCode: widget.me['can_enter_code'] == true,
                    ),
                  ));
                  widget.onChanged?.call();
                },
              ),
            SwitchListTile(
              secondary: Icon(Icons.visibility_off_outlined, color: b.accent),
              title: const Text('بحث مخفي'),
              subtitle: Text(_canPrivate
                  ? 'لما تدوّر على رقم، صاحبه مش هيعرف اسمك.'
                  : 'لمشتركين Pro'),
              value: _private,
              onChanged: _busy || !_canPrivate ? null : _setPrivate,
            ),
          ]),

          _section('تمييز المتصل', [
            ListTile(
              leading: const Icon(Icons.phone_in_talk_outlined),
              title: const Text('إعدادات تمييز المتصل'),
              trailing: const Icon(Icons.chevron_left),
              onTap: () => Navigator.of(context)
                  .push(MaterialPageRoute(builder: (_) => const CallerIdScreen())),
            ),
          ]),

          _section('المظهر', [
            ValueListenableBuilder<String>(
              valueListenable: AppTheme.choice,
              builder: (context, choice, _) => ListTile(
                leading: Icon(theme.brightness == Brightness.dark ? Icons.dark_mode_outlined : Icons.light_mode_outlined),
                title: const Text('الشكل'),
                subtitle: Text(_themeNames[choice] ?? choice),
                trailing: const Icon(Icons.chevron_left),
                onTap: _chooseTheme,
              ),
            ),
          ]),

          _section('المساعدة', [
            ListTile(
              leading: const Icon(Icons.support_agent),
              title: const Text('بلّغ عن مشكلة'),
              trailing: const Icon(Icons.chevron_left),
              onTap: () => Navigator.of(context)
                  .push(MaterialPageRoute(builder: (_) => const LogScreen())),
            ),
            ListTile(
              leading: Icon(Icons.logout, color: b.red),
              title: Text('تسجيل الخروج', style: TextStyle(color: b.red)),
              onTap: _signOut,
            ),
          ]),

          const SizedBox(height: 24),
          Center(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(9),
              child: Image.asset('assets/branding/icon.png', width: 36, height: 36),
            ),
          ),
          const SizedBox(height: 6),
          Text('CallerReveal · $appVersionLabel',
              textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }
}
