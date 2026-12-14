import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../api.dart';
import '../config.dart';
import '../logger.dart';
import 'log_screen.dart';
import 'name_screen.dart';

/// My photo, my name and (for Pro) private search.
class AccountScreen extends StatefulWidget {
  const AccountScreen({super.key, required this.me});

  final Map<String, dynamic> me;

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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('حسابي')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Center(
            child: Stack(
              children: [
                CircleAvatar(
                  radius: 56,
                  backgroundImage: _photo != null ? NetworkImage(_photo!) : null,
                  child: _photo == null ? const Icon(Icons.person, size: 56) : null,
                ),
                Positioned(
                  bottom: 0,
                  left: 0,
                  child: IconButton.filled(
                    onPressed: _busy ? null : _choosePhoto,
                    icon: _busy
                        ? const SizedBox(
                            width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.camera_alt),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            _photoStatus == 'hidden'
                ? 'صورتك اتخفت بسبب بلاغات من مستخدمين. اختار صورة تانية مناسبة.'
                : 'الصورة بتظهر للناس لما يدوّروا على رقمك أو تتصل بيهم.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
                color: _photoStatus == 'hidden' ? theme.colorScheme.error : null),
          ),
          const SizedBox(height: 24),
          Card(
            child: ListTile(
              leading: const Icon(Icons.badge_outlined),
              title: Text(_name),
              subtitle: const Text('اسمك اللي بيظهر للناس'),
              trailing: const Icon(Icons.edit),
              onTap: _editName,
            ),
          ),
          Card(
            child: SwitchListTile(
              secondary: const Icon(Icons.visibility_off),
              title: const Text('بحث مخفي'),
              subtitle: Text(_canPrivate
                  ? 'لما تدوّر على رقم، صاحبه مش هيعرف اسمك.'
                  : 'لمشتركين Pro: صاحب الرقم مش هيعرف إنك اللي دوّرت.'),
              value: _private,
              onChanged: _busy || !_canPrivate ? null : _setPrivate,
            ),
          ),
          Card(
            child: ListTile(
              leading: const Text('G', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 22)),
              title: Text(_email == null ? 'اربط حساب جوجل' : 'مربوط بجوجل'),
              subtitle: Text(_email ?? 'علشان تقدر تدخل بجوجل من غير كود.',
                  textDirection: _email == null ? null : TextDirection.ltr),
              trailing: _email == null
                  ? FilledButton(onPressed: _busy ? null : _linkGoogle, child: const Text('اربط'))
                  : const Icon(Icons.check_circle, color: Colors.green),
              onTap: _busy || _email != null ? null : _linkGoogle,
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.support_agent),
              title: const Text('بلّغ عن مشكلة'),
              subtitle: const Text('لو فيه حاجة مش شغالة، قولّنا.'),
              trailing: const Icon(Icons.chevron_left),
              onTap: () => Navigator.of(context)
                  .push(MaterialPageRoute(builder: (_) => const LogScreen())),
            ),
          ),
          const SizedBox(height: 16),
          Text(appVersionLabel,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline)),
          SizedBox(height: 16 + MediaQuery.of(context).viewPadding.bottom),
        ],
      ),
    );
  }
}
