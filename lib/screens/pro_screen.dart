import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';

/// What Pro gives, the plans (Pro and Pro Family, monthly or yearly), and the family.
/// Buying comes later with Google Play billing.
class ProScreen extends StatefulWidget {
  const ProScreen({super.key, required this.me});

  final Map<String, dynamic> me;

  @override
  State<ProScreen> createState() => _ProScreenState();
}

class _ProScreenState extends State<ProScreen> {
  static const _features = [
    (Icons.all_inclusive, 'بحث بلا حدود', 'دوّر على أي عدد من الأرقام كل يوم.'),
    (Icons.block, 'من غير إعلانات', 'التطبيق كله من غير إعلانات.'),
    (Icons.visibility, 'مين بحث عن رقمي', 'شوف أسامي الناس اللي دوّروا عليك ببلاش.'),
    (Icons.visibility_off, 'بحث مخفي', 'دوّر على أي رقم من غير ما صاحبه يعرف إنك إنت.'),
    (Icons.workspace_premium, 'علامة PRO', 'تظهر جنب اسمك للناس.'),
  ];
  static const _planNames = {'monthly': 'شهري', 'yearly': 'سنوي'};

  Map<String, dynamic>? _family;
  final _code = TextEditingController();
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _loadFamily();
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _loadFamily() async {
    try {
      final f = await Api.familyStatus();
      if (mounted) setState(() => _family = f);
    } catch (_) {
      if (mounted) setState(() => _family = const {'role': 'none'});
    }
  }

  void _snack(String t) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));

  Future<void> _run(Future<Map<String, dynamic>> Function() call, String done) async {
    setState(() => _busy = true);
    try {
      await call();
      _snack(done);
      await _loadFamily();
    } on ApiError catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _planCard(String title, String sub, IconData icon) => Card(
        child: ListTile(
          leading: Icon(icon, color: Theme.of(context).colorScheme.primary),
          title: Text(title),
          subtitle: Text(sub),
          trailing: const Wrap(spacing: 6, children: [
            Chip(label: Text('شهري')),
            Chip(label: Text('سنوي')),
          ]),
        ),
      );

  Widget _familySection() {
    final f = _family;
    final theme = Theme.of(context);
    if (f == null) return const Center(child: CircularProgressIndicator());
    final max = (f['max'] as num?)?.toInt() ?? 4;

    if (f['role'] == 'owner') {
      final members = ((f['members'] as List?) ?? const []).cast<Map>();
      final code = f['code'] as String? ?? '';
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('عيلتك (${members.length + 1} من $max)', style: theme.textTheme.titleMedium),
              const SizedBox(height: 8),
              const Text('ابعت الكود ده لأفراد عيلتك، يكتبوه في صفحة Pro عندهم ويبقوا Pro على طول.'),
              const SizedBox(height: 8),
              SelectableText(code,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.headlineSmall?.copyWith(letterSpacing: 4)),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  TextButton.icon(
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: code));
                      _snack('الكود اتنسخ.');
                    },
                    icon: const Icon(Icons.copy),
                    label: const Text('انسخ'),
                  ),
                  TextButton.icon(
                    onPressed: members.length + 1 >= max
                        ? null
                        : () => launchUrl(
                              Uri.parse('https://wa.me/?text=${Uri.encodeComponent('انضم لعيلتي في CallerReveal Pro. افتح التطبيق ← Pro ← "عندي كود عيلة" واكتب: $code')}'),
                              mode: LaunchMode.externalApplication),
                    icon: const Icon(Icons.share),
                    label: const Text('ابعت على واتساب'),
                  ),
                ],
              ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.star),
                title: const Text('إنت (صاحب الاشتراك)'),
              ),
              for (final m in members)
                ListTile(
                  leading: const Icon(Icons.person),
                  title: Text(m['name'] as String? ?? 'فرد'),
                  trailing: TextButton(
                    onPressed: _busy
                        ? null
                        : () => _run(() => Api.familyRemove(m['user_id'] as String), 'اتشال من العيلة.'),
                    child: const Text('شيل'),
                  ),
                ),
            ],
          ),
        ),
      );
    }

    if (f['role'] == 'member') {
      return Card(
        child: ListTile(
          leading: const Icon(Icons.family_restroom),
          title: Text('إنت في عيلة ${f['owner_name'] ?? ''}'),
          subtitle: Text(f['active'] == true ? 'Pro شغال عندك من اشتراك العيلة.' : 'اشتراك العيلة مش شغال دلوقتي.'),
          trailing: TextButton(
            onPressed: _busy ? null : () => _run(Api.familyLeave, 'خرجت من العيلة.'),
            child: const Text('اخرج'),
          ),
        ),
      );
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('عندك كود عيلة؟', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            TextField(
              controller: _code,
              textCapitalization: TextCapitalization.characters,
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(
                hintText: 'FXXXXXX',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: const Icon(Icons.check),
                  onPressed: _busy
                      ? null
                      : () => _run(() => Api.familyJoin(_code.text.trim()), 'تمام! إنت دلوقتي Pro مع العيلة.'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final plan = widget.me['pro_plan'] as String?;
    return Scaffold(
      appBar: AppBar(title: const Text('CallerReveal Pro')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(20, 20, 20, 32 + MediaQuery.of(context).viewPadding.bottom),
        children: [
          Icon(Icons.workspace_premium, size: 64, color: Colors.amber.shade700),
          const SizedBox(height: 8),
          Text(
            plan != null ? 'إنت مشترك Pro (${_planNames[plan] ?? plan})' : 'اشترك في Pro',
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineSmall,
          ),
          const SizedBox(height: 16),
          for (final (icon, title, text) in _features)
            ListTile(
              leading: Icon(icon, color: theme.colorScheme.primary),
              title: Text(title),
              subtitle: Text(text),
            ),
          const SizedBox(height: 16),
          Text('الاشتراكات', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          _planCard('Pro', 'ليك إنت بس', Icons.person),
          _planCard('Pro Family', 'لحد ${(_family?['max'] as num?)?.toInt() ?? 4} أشخاص، كل واحد بحسابه', Icons.family_restroom),
          const SizedBox(height: 4),
          Text('الاشتراك هيتفتح لما التطبيق ينزل على Google Play.',
              textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
          const SizedBox(height: 20),
          Text('Pro Family', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          _familySection(),
        ],
      ),
    );
  }
}
