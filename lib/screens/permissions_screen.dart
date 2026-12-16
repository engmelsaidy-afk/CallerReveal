import 'package:flutter/material.dart';

import '../native.dart';
import 'other_apps_steps.dart';

/// Shown once after sign-in: turns on everything caller ID needs, one tap each.
class PermissionsScreen extends StatefulWidget {
  const PermissionsScreen({super.key});

  @override
  State<PermissionsScreen> createState() => _PermissionsScreenState();
}

class _PermissionsScreenState extends State<PermissionsScreen> with WidgetsBindingObserver {
  Map<String, dynamic> _st = const {};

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
    if (mounted) setState(() => _st = st);
  }

  Future<void> _done() async {
    await NativeCallerId.setOnboarded();
    if (mounted) Navigator.of(context).pop();
  }

  Widget _step(int n, String title, String why, bool ok, Future<void> Function() fix) {
    final theme = Theme.of(context);
    return Card(
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: ok ? Colors.green : theme.colorScheme.primaryContainer,
          child: ok ? const Icon(Icons.check, color: Colors.white) : Text('$n'),
        ),
        title: Text(title),
        subtitle: Text(why),
        trailing: ok
            ? null
            : FilledButton(
                onPressed: () async {
                  await fix();
                  await Future.delayed(const Duration(milliseconds: 500));
                  _load();
                },
                child: const Text('فعّل'),
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final role = _st['role'] == true;
    final overlay = _st['overlay'] == true;
    final phone = _st['phoneState'] == true;
    final notif = _st['notifications'] == true;
    final battery = _st['battery'] == true;
    final all = role && overlay && phone && notif && battery;
    return Scaffold(
      appBar: AppBar(title: const Text('جهّز تمييز المتصل'), automaticallyImplyLeading: false),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text(
              'علشان تعرف مين بيتصل وقت الرنة، وتقدر تضيف اسم أي رقم بعد المكالمة، فعّل الحاجات دي:',
            ),
            const SizedBox(height: 12),
            _step(1, 'تمييز المتصل', 'اختار CallerReveal لتمييز المكالمات وحظر المزعجين', role,
                () async {
              await NativeCallerId.requestRole();
              await NativeCallerId.sync();
            }),
            _step(2, 'الظهور فوق التطبيقات', 'علشان النافذة الملوّنة تظهر وقت المكالمة. '
                'هتفتح صفحة الإعدادات: فعّل CallerReveal وارجع', overlay,
                NativeCallerId.requestOverlay),
            _step(3, 'حالة المكالمة', 'علشان نسألك "مين اللي كلمك؟" بعد ما المكالمة تخلص. '
                'مش بنقرا سجل مكالماتك', phone, NativeCallerId.requestPhoneState),
            _step(4, 'الإشعارات', 'للمكالمات المحظورة، ولو النافذة مش مسموحة', notif,
                NativeCallerId.requestRole),
            _step(5, 'البطارية: غير مقيّد',
                'علشان الموبايل ميقطعش النت عن التطبيق وقت المكالمة. '
                'هتفتح صفحة التطبيق: ادخل على "البطارية" واختار "غير مقيّد" (Unrestricted)، وارجع هنا',
                battery, NativeCallerId.openBattery),
            const OtherAppsSteps(firstNumber: 6),
            const SizedBox(height: 24),
            FilledButton(
              onPressed: _done,
              child: Text(all ? 'يلا نبدأ' : 'كمّل وبعدين'),
            ),
            if (!all)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'تقدر تفعّلها بعدين من "تمييز المتصل" في الصفحة الرئيسية.',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
