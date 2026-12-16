import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../brand.dart';

/// What Pro gives, the plans (Pro and Pro Family, monthly or yearly), and the family.
/// Buying comes later with Google Play billing.
class ProScreen extends StatefulWidget {
  const ProScreen({super.key, required this.me});

  final Map<String, dynamic> me;

  @override
  State<ProScreen> createState() => _ProScreenState();
}

class _ProScreenState extends State<ProScreen> {
  static const _planNames = {'monthly': 'شهري', 'yearly': 'سنوي'};
  static const _proBenefits = [
    'بحث بلا حدود عن أي رقم',
    'من غير إعلانات خالص',
    'مين بحث عن رقمك ببلاش',
    'ابحث من غير ما اسمك يظهر',
    'علامة Pro جنب اسمك',
  ];

  bool _yearly = false;
  final _pages = PageController(viewportFraction: 0.88);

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
    _pages.dispose();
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

  /// Price from the server settings (price_pro_monthly, ...), or "soon".
  String _price(String plan) {
    final prices = (widget.me['prices'] as Map?) ?? const {};
    final v = '${prices['${plan}_${_yearly ? 'yearly' : 'monthly'}'] ?? ''}'.trim();
    return v.isEmpty ? 'قريبًا' : v;
  }

  Widget _planCard({
    required String plan,
    required String title,
    required String sub,
    required IconData icon,
    required Color color,
    required Color soft,
    required Color onColor,
    required List<String> benefits,
    String? badge,
  }) {
    final b = Brand.of(context);
    final current = widget.me['pro_tier'] == plan || (plan == 'pro' && widget.me['pro_plan'] != null && widget.me['pro_tier'] == null);
    final price = _price(plan);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Container(
        decoration: BoxDecoration(
          color: b.surface,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: color, width: 2),
        ),
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(color: soft, borderRadius: BorderRadius.circular(14)),
                child: Icon(icon, color: color, size: 28),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(title, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
                  Text(sub, style: TextStyle(fontSize: 13, color: b.muted)),
                ]),
              ),
              if (badge != null)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                  decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(999)),
                  child: Text(badge, style: TextStyle(color: onColor, fontSize: 12, fontWeight: FontWeight.w800)),
                ),
            ]),
            const SizedBox(height: 14),
            for (final line in benefits)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(children: [
                  Icon(Icons.check_circle, size: 18, color: b.green),
                  const SizedBox(width: 10),
                  Expanded(child: Text(line, style: const TextStyle(fontSize: 15))),
                ]),
              ),
            const Spacer(),
            Divider(color: b.border),
            Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Text(price, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800)),
              const SizedBox(width: 6),
              if (price != 'قريبًا')
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(_yearly ? 'جنيه / سنة' : 'جنيه / شهر', style: TextStyle(color: b.muted)),
                ),
            ]),
            const SizedBox(height: 10),
            FilledButton(
              onPressed: null, // Google Play billing comes later
              style: FilledButton.styleFrom(
                backgroundColor: color,
                foregroundColor: onColor,
                disabledBackgroundColor: color.withValues(alpha: 0.35),
                disabledForegroundColor: onColor,
                minimumSize: const Size.fromHeight(50),
              ),
              child: Text(current ? 'اشتراكك الحالي' : 'الاشتراك قريبًا على Google Play'),
            ),
          ],
        ),
      ),
    );
  }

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
    final b = Brand.of(context);
    final theme = Theme.of(context);
    final plan = widget.me['pro_plan'] as String?;
    final max = (_family?['max'] as num?)?.toInt() ?? 4;
    return Scaffold(
      appBar: AppBar(title: const Text('اشترك في Pro')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(0, 16, 0, 32 + MediaQuery.of(context).viewPadding.bottom),
        children: [
          if (plan != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Card(
                color: b.greenSoft,
                child: ListTile(
                  leading: Icon(Icons.workspace_premium, color: b.green),
                  title: Text('إنت مشترك Pro (${_planNames[plan] ?? plan})',
                      style: TextStyle(color: b.onGreenSoft, fontWeight: FontWeight.w700)),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: false, label: Text('شهري')),
                ButtonSegment(value: true, label: Text('سنوي')),
              ],
              selected: {_yearly},
              showSelectedIcon: false,
              onSelectionChanged: (s) => setState(() => _yearly = s.first),
            ),
          ),
          const SizedBox(height: 14),
          SizedBox(
            height: 470,
            child: PageView(
              controller: _pages,
              children: [
                _planCard(
                  plan: 'pro',
                  title: 'Pro',
                  sub: 'لشخص واحد',
                  icon: Icons.person,
                  color: b.accent,
                  soft: b.blueSoft,
                  onColor: b.onAccent,
                  benefits: _proBenefits,
                ),
                _planCard(
                  plan: 'family',
                  title: 'Pro العائلي',
                  sub: 'لحد $max أشخاص',
                  icon: Icons.family_restroom,
                  color: b.green,
                  soft: b.greenSoft,
                  onColor: theme.colorScheme.onSecondary,
                  badge: 'الأوفر',
                  benefits: [
                    'كل مميزات Pro لكل فرد',
                    'ضيف لحد ${max - 1} أفراد بكود العيلة',
                    'تشيل أي فرد في أي وقت',
                    'اشتراك واحد ودفع واحد',
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text('اسحب علشان تقارن بين الاشتراكين',
              textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: b.muted)),
          const SizedBox(height: 20),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Pro العائلي', style: theme.textTheme.titleMedium),
                const SizedBox(height: 8),
                _familySection(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
