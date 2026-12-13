import 'package:flutter/material.dart';

/// What Pro gives. Buying comes later with Google Play billing.
class ProScreen extends StatelessWidget {
  const ProScreen({super.key, required this.me});

  final Map<String, dynamic> me;

  static const _features = [
    (Icons.all_inclusive, 'بحث بلا حدود', 'دوّر على أي عدد من الأرقام كل يوم.'),
    (Icons.block, 'من غير إعلانات', 'التطبيق كله من غير إعلانات.'),
    (Icons.visibility, 'مين بحث عن رقمي', 'شوف أسامي الناس اللي دوّروا عليك ببلاش.'),
    (Icons.visibility_off, 'بحث مخفي', 'دوّر على أي رقم من غير ما صاحبه يعرف إنك إنت.'),
    (Icons.workspace_premium, 'علامة PRO', 'تظهر جنب اسمك للناس.'),
  ];

  static const _plans = {'monthly': 'شهري', 'yearly': 'سنوي', 'lifetime': 'مدى الحياة'};

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final plan = me['pro_plan'] as String?;
    return Scaffold(
      appBar: AppBar(title: const Text('CallerReveal Pro')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Icon(Icons.workspace_premium, size: 64, color: Colors.amber.shade700),
          const SizedBox(height: 8),
          Text(
            plan != null ? 'إنت مشترك Pro (${_plans[plan] ?? plan})' : 'اشترك في Pro',
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineSmall,
          ),
          const SizedBox(height: 20),
          for (final (icon, title, text) in _features)
            ListTile(
              leading: Icon(icon, color: theme.colorScheme.primary),
              title: Text(title),
              subtitle: Text(text),
            ),
          const SizedBox(height: 20),
          if (plan == null) ...[
            for (final e in _plans.entries)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: OutlinedButton(
                  onPressed: null,
                  child: Text('${e.value} · قريبًا'),
                ),
              ),
            const SizedBox(height: 8),
            Text(
              'الاشتراك هيتفتح لما التطبيق ينزل على Google Play.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
          ],
        ],
      ),
    );
  }
}
