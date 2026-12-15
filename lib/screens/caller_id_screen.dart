import 'package:flutter/material.dart';

import '../logger.dart';
import '../native.dart';

/// Caller ID settings: permissions, test the colored card, last calls checked,
/// block hidden numbers, other caller ID apps, turn it off.
class CallerIdScreen extends StatefulWidget {
  const CallerIdScreen({super.key});

  @override
  State<CallerIdScreen> createState() => _CallerIdScreenState();
}

class _CallerIdScreenState extends State<CallerIdScreen> with WidgetsBindingObserver {
  Map<String, dynamic> _st = const {};
  bool _blockHidden = false;
  List<Map<String, String>> _others = const [];
  List<String> _calls = const [];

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
    final others = await NativeCallerId.otherCallerApps();
    final log = await Log.read();
    final calls = log
        .split('\n')
        .where((l) => l.contains('📞'))
        .toList()
        .reversed
        .take(10)
        .toList();
    if (!mounted) return;
    setState(() {
      _st = st;
      _blockHidden = bh;
      _others = others;
      _calls = calls;
    });
  }

  void _snack(String t) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));

  // "14/12 22:54:02  📞 •••951 → no_data (812ms unknown overlay unconfirmed)" -> readable
  ({String time, String number, String result, IconData icon, Color color}) _parse(String line) {
    final m = RegExp(r'^(\S+ \S+)\s+📞 (\S*) → (\S+)').firstMatch(line);
    final time = m?.group(1)?.substring(6, 11) ?? '';
    final day = m?.group(1)?.substring(0, 5) ?? '';
    final number = m?.group(2) ?? '';
    final r = m?.group(3) ?? '';
    return switch (r) {
      'shown' => (time: '$day $time', number: number, result: 'ظهر الاسم', icon: Icons.check_circle, color: Colors.green),
      'no_data' => (time: '$day $time', number: number, result: 'رقم مش معروف لسه', icon: Icons.help_outline, color: Colors.blueGrey),
      'blocked' => (time: '$day $time', number: number, result: 'اتحظرت', icon: Icons.block, color: Colors.red),
      'hidden_number' => (time: '$day $time', number: 'مخفي', result: 'رقم مخفي', icon: Icons.phone_disabled, color: Colors.blueGrey),
      'hidden_blocked' => (time: '$day $time', number: 'مخفي', result: 'رقم مخفي اتحظر', icon: Icons.block, color: Colors.red),
      'not_configured' => (time: '$day $time', number: number, result: 'محتاج تفتح التطبيق مرة', icon: Icons.warning_amber, color: Colors.orange),
      'server_error' => (time: '$day $time', number: number, result: 'السيرفر ما ردش', icon: Icons.cloud_off, color: Colors.orange),
      _ => r.startsWith('network_error')
          ? (time: '$day $time', number: number, result: 'مفيش إنترنت', icon: Icons.wifi_off, color: Colors.orange)
          : (time: '$day $time', number: number, result: r, icon: Icons.info_outline, color: Colors.blueGrey),
    };
  }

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
                for (final app in _others)
                  Card(
                    color: theme.colorScheme.errorContainer,
                    child: ListTile(
                      leading: const Icon(Icons.warning_amber),
                      title: Text('عندك ${app['name']}'),
                      subtitle: Text('نافذته ممكن تغطي على نافذة CallerReveal. اقفل عرض المتصل فيه أو امسحه.'),
                      trailing: TextButton(
                        onPressed: () => NativeCallerId.openAppSettings(app['package']!),
                        child: const Text('افتح'),
                      ),
                    ),
                  ),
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
                const SizedBox(height: 16),
                Text('آخر المكالمات اللي اتفحصت', style: theme.textTheme.titleMedium),
                const SizedBox(height: 8),
                if (_calls.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(12),
                    child: Text('لسه مفيش مكالمات اتفحصت. الأرقام المتسجلة عندك مش بتتفحص.'),
                  )
                else
                  Card(
                    child: Column(
                      children: [
                        for (final line in _calls)
                          Builder(builder: (_) {
                            final c = _parse(line);
                            return ListTile(
                              dense: true,
                              leading: Icon(c.icon, color: c.color),
                              title: Text(c.result),
                              subtitle: Text(c.number, textDirection: TextDirection.ltr, textAlign: TextAlign.right),
                              trailing: Text(c.time, textDirection: TextDirection.ltr),
                            );
                          }),
                      ],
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
