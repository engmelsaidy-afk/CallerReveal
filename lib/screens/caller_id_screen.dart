import 'package:flutter/material.dart';

import '../native.dart';
import 'other_apps_steps.dart';

/// Caller ID settings: permissions, other caller ID apps, test the colored card,
/// block hidden numbers, turn it off. (Calls checked are only in the problem-report log.)
class CallerIdScreen extends StatefulWidget {
  const CallerIdScreen({super.key});

  @override
  State<CallerIdScreen> createState() => _CallerIdScreenState();
}

class _CallerIdScreenState extends State<CallerIdScreen> with WidgetsBindingObserver {
  Map<String, dynamic> _st = const {};
  bool _blockHidden = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  Future<void> _load() async {
    final st = await NativeCallerId.status();
    final bh = await NativeCallerId.blockHidden();
    if (!mounted) return;
    setState(() {
      _st = st;
      _blockHidden = bh;
    });
  }

  void _snack(String t) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));

  Widget _perm(String title, String sub, bool? ok, VoidCallback fix) => Card(
        child: ListTile(
          leading: Icon(ok == true ? Icons.check_circle : Icons.error_outline,
              color: ok == true ? Colors.green : Colors.orange),
          title: Text(title),
          subtitle: Text(sub),
          trailing: ok == true ? null : FilledButton(onPressed: fix, child: const Text('فعّل')),
        ),
      );

  Future<void> _test() async {
    if (_st['overlay'] != true) {
      _snack('فعّل "الظهور فوق التطبيقات" الأول علشان النافذة تظهر.');
      return;
    }
    const samples = [
      ('SPAM', '⚠️ سبام: شركة تسويق', '0100 000 0001', '37 بلاغ · مبيعات وتسويق', null),
      ('SUSPICIOUS', '⚠️ مشبوه', '0100 000 0002', '4 بلاغات · إزعاج', null),
      ('CONFIRMED', 'أحمد محمد', '0100 000 0003', null, null),
      ('UNCONFIRMED', 'رقم مش معروف لسه', '0100 000 0004', null, 'بعد المكالمة: أضف اسمه وساعد غيرك'),
    ];
    for (final (kind, title, line1, line2, hint) in samples) {
      await NativeCallerId.testOverlay(kind, title, line1, line2: line2, hint: hint);
      await Future.delayed(const Duration(seconds: 3));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final supported = _st['supported'] == true;
    return Scaffold(
      appBar: AppBar(title: const Text('إعدادات تمييز المتصل')),
      body: !supported
          ? const Center(
              child: Padding(
              padding: EdgeInsets.all(24),
              child: Text('تمييز المتصل محتاج أندرويد 10 أو أحدث.', textAlign: TextAlign.center),
            ))
          : ListView(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 32 + MediaQuery.of(context).viewPadding.bottom),
              children: [
                Text('الأذونات', style: theme.textTheme.titleMedium),
                const SizedBox(height: 8),
                _perm('تمييز المتصل', 'CallerReveal هو التطبيق المختار لتمييز المتصل', _st['role'] == true,
                    () async {
                  await NativeCallerId.requestRole();
                  await NativeCallerId.sync();
                  _load();
                }),
                _perm('الإشعارات', 'علشان "أضف اسمه" والمكالمات المحظورة', _st['notifications'] == true,
                    () async {
                  await NativeCallerId.requestRole();
                  _load();
                }),
                _perm('الظهور فوق التطبيقات', 'علشان النافذة الملوّنة وقت المكالمة', _st['overlay'] == true,
                    () => NativeCallerId.requestOverlay()),
                _perm('حالة المكالمة', 'علشان نسألك "مين اللي كلمك؟" بعد ما المكالمة تخلص', _st['phoneState'] == true,
                    () async {
                  await NativeCallerId.requestPhoneState();
                  await Future.delayed(const Duration(milliseconds: 500));
                  _load();
                }),
                _perm('البطارية: غير مقيّد',
                    'علشان النت ميتقطعش عن التطبيق وقت المكالمة. ادخل "البطارية" واختار "غير مقيّد"',
                    _st['battery'] == true, () => NativeCallerId.openBattery()),
                const SizedBox(height: 8),
                Text('التطبيقات التانية', style: theme.textTheme.titleMedium),
                const SizedBox(height: 8),
                const OtherAppsSteps(),
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  onPressed: _test,
                  icon: const Icon(Icons.palette_outlined),
                  label: const Text('جرّب النافذة (الألوان الأربعة)'),
                ),
                const SizedBox(height: 16),
                Card(
                  child: SwitchListTile(
                    secondary: const Icon(Icons.phone_disabled),
                    title: const Text('احظر الأرقام المخفية'),
                    subtitle: const Text('أي حد مخبّي رقمه، المكالمة تترفض لوحدها.'),
                    value: _blockHidden,
                    onChanged: (v) async {
                      await NativeCallerId.setBlockHidden(v);
                      setState(() => _blockHidden = v);
                    },
                  ),
                ),
                const SizedBox(height: 24),
                TextButton.icon(
                  onPressed: () => NativeCallerId.openDefaultApps(),
                  icon: const Icon(Icons.power_settings_new),
                  label: const Text('إيقاف تمييز المتصل'),
                ),
                Text(
                  'هيفتحلك إعدادات أندرويد: اختار "تطبيق تمييز المتصل والحماية من السبام" وغيّره.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
    );
  }
}
