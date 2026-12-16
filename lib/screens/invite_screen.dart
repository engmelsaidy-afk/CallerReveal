import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../brand.dart';
import '../native.dart';
import '../phone_utils.dart';

/// Shows my invite code, how many friends joined, and shares the invite on WhatsApp.
/// Rewards and the download link come from the server (app_settings / reward_rules),
/// so they can change without updating the app.
class InviteScreen extends StatefulWidget {
  const InviteScreen(
      {super.key, required this.referral, this.canEnterCode = false, this.firstTime = false});

  /// Set after a new sign-up: the home screen opens this screen once.
  static bool offerAfterSignup = false;

  final Map<String, dynamic> referral;

  /// Opened right after sign-up: short intro and a "later" button.
  final bool firstTime;

  /// True for a few days after sign-up if no friend's code was entered yet.
  final bool canEnterCode;

  @override
  State<InviteScreen> createState() => _InviteScreenState();
}

class _InviteScreenState extends State<InviteScreen> {
  late bool _canEnter = widget.canEnterCode;
  final _friendCode = TextEditingController();
  bool _busy = false;
  String? _codeError;

  Map<String, dynamic> get referral => widget.referral;

  @override
  void dispose() {
    _friendCode.dispose();
    super.dispose();
  }

  Future<void> _applyCode() async {
    setState(() {
      _busy = true;
      _codeError = null;
    });
    try {
      await Api.applyReferral(_friendCode.text.trim());
      setState(() => _canEnter = false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('شكرًا، الكود اتسجل وصاحبك هياخد مكافأته.')));
      }
    } on ApiError catch (e) {
      setState(() => _codeError = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String get _code => referral['code'] as String? ?? '';
  String get _link => referral['link'] as String? ?? '';

  String get _message => 'جرّب CallerReveal: بيعرّفك مين بيتصل بيك ويحذّرك من السبام.\n'
      'نزّله من هنا: $_link\n'
      'ولما تسجّل اكتب كود الدعوة بتاعي: $_code';

  Future<void> _shareWhatsApp(BuildContext context) async {
    // Image + text to WhatsApp's share screen ("My status", groups, chats).
    try {
      final img = await rootBundle.load('assets/branding/invite.jpg');
      if (await NativeCallerId.shareWhatsApp(_message, img.buffer.asUint8List())) return;
    } catch (_) {}
    if (!context.mounted) return;
    final uri = Uri.parse('https://wa.me/?text=${Uri.encodeComponent(_message)}');
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('مقدرناش نفتح واتساب. انسخ الرسالة وابعتها بنفسك.')),
      );
    }
  }

  void _copy(BuildContext context, String text, String done) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(done)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final joined = (referral['joined'] as num?)?.toInt() ?? 0;
    final points = (referral['points'] as num?)?.toInt() ?? 0;
    final rewards = ((referral['rewards'] as List?) ?? const [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();

    int? bonusEvery;
    var bonusAmount = 0;
    for (final r in rewards) {
      final every = (r['every_n'] as num?)?.toInt() ?? 1;
      if (every > 1) {
        bonusEvery = every;
        bonusAmount = (r['amount'] as num?)?.toInt() ?? 0;
      }
    }
    return Scaffold(
      appBar: AppBar(title: const Text('ادعي أصحابك')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          if (widget.firstTime) ...[
            Text('ادعي أصحابك واكسب نقاط 🎁',
                textAlign: TextAlign.center, style: theme.textTheme.headlineSmall),
            const SizedBox(height: 8),
            Text(
              rewards.isEmpty
                  ? 'كل ما أصحابك يستخدموا CallerReveal، الأسامي بتبقى أدق ليك وليهم.'
                  : 'كل ما أصحابك يستخدموا CallerReveal، الأسامي بتبقى أدق، وإنت تكسب: '
                      '${rewards.map(_rewardText).join('، و')}.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            Card(
              color: theme.colorScheme.secondaryContainer,
              child: const ListTile(
                leading: Icon(Icons.tips_and_updates),
                title: Text('توصل لكل أصحابك مرة واحدة'),
                subtitle: Text('لما واتساب يفتح، اختار "حالتي" (My status) في أول القايمة، '
                    'أو ابعتها لجروب العيلة والشغل.'),
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _code.isEmpty ? null : () => _shareWhatsApp(context),
              icon: const Icon(Icons.chat),
              label: const Text('شارك على واتساب'),
              style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF25D366),
                  minimumSize: const Size.fromHeight(52)),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('بعدين'),
            ),
            const Divider(height: 32),
          ],
          _rewardCards(context, rewards),
          if (bonusEvery != null) ...[
            const SizedBox(height: 12),
            _progress(context, joined, bonusEvery, bonusAmount),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(child: _stat(context, '$joined', 'صديق اشترك لحد دلوقتي')),
              const SizedBox(width: 12),
              Expanded(child: _stat(context, '$points', 'نقطة كسبتها منهم')),
            ],
          ),
          const SizedBox(height: 24),
          Text('كود الدعوة بتاعك', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          Card(
            child: ListTile(
              title: Text(_code,
                  textDirection: TextDirection.ltr,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.headlineMedium?.copyWith(letterSpacing: 6)),
              trailing: IconButton(
                tooltip: 'نسخ',
                icon: const Icon(Icons.copy),
                onPressed: () => _copy(context, _code, 'الكود اتنسخ'),
              ),
            ),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _code.isEmpty ? null : () => _shareWhatsApp(context),
            icon: const Icon(Icons.chat),
            label: const Text('ابعت الدعوة على واتساب'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _code.isEmpty ? null : () => _copy(context, _message, 'الرسالة اتنسخت'),
            icon: const Icon(Icons.content_copy),
            label: const Text('انسخ الرسالة'),
          ),
          const SizedBox(height: 24),
          Text('المكافآت', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          if (rewards.isEmpty)
            const Text('مفيش مكافآت دلوقتي.')
          else
            for (final r in rewards)
              ListTile(
                dense: true,
                leading: const Icon(Icons.card_giftcard),
                title: Text(_rewardText(r)),
              ),
          if (_canEnter) ...[
            const Divider(height: 40),
            Text('صاحبك بعتلك كود؟', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            TextField(
              controller: _friendCode,
              maxLength: 6,
              textCapitalization: TextCapitalization.characters,
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(
                labelText: 'كود دعوة صاحبك',
                border: const OutlineInputBorder(),
                errorText: _codeError,
                suffixIcon: _busy
                    ? const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox(
                            width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                      )
                    : IconButton(icon: const Icon(Icons.check), onPressed: _applyCode),
              ),
              onSubmitted: (_) => _busy ? null : _applyCode(),
            ),
            Text('متاح لفترة قصيرة بعد التسجيل بس.', style: theme.textTheme.bodySmall),
          ],
          const SizedBox(height: 16),
          Text(
            'صاحبك ينزّل التطبيق، ولما يسجّل يكتب الكود ${ltr(_code)}، فيتحسب ليك.',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }

  /// "+1 for every friend" and "+10 more every 10 friends", from the server's reward rules.
  Widget _rewardCards(BuildContext context, List<Map<String, dynamic>> rewards) {
    final b = Brand.of(context);
    if (rewards.isEmpty) return const SizedBox.shrink();
    return Row(
      children: [
        for (var i = 0; i < rewards.length && i < 2; i++) ...[
          if (i > 0) const SizedBox(width: 10),
          Expanded(
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
              decoration: BoxDecoration(
                color: (rewards[i]['every_n'] as num? ?? 1) > 1 ? b.greenSoft : b.surface,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: b.border),
              ),
              child: Column(children: [
                Text('+${rewards[i]['amount']}',
                    style: TextStyle(fontSize: 32, fontWeight: FontWeight.w800, color: b.green, height: 1.1)),
                Text((rewards[i]['every_n'] as num? ?? 1) > 1 ? 'نقاط إضافية' : 'نقطة',
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                Text(
                  (rewards[i]['every_n'] as num? ?? 1) > 1
                      ? 'مع كل ${rewards[i]['every_n']} أصدقاء'
                      : 'لكل صديق يشترك',
                  style: TextStyle(fontSize: 12, color: b.muted),
                ),
              ]),
            ),
          ),
        ],
      ],
    );
  }

  /// 7 of 10 friends: "3 more and you get +10 extra points".
  Widget _progress(BuildContext context, int joined, int every, int amount) {
    final b = Brand.of(context);
    final done = joined % every;
    final left = every - done;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              const Expanded(
                  child: Text('لحد المكافأة الجاية', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
              Text('$done', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: b.green)),
              Text(' من $every', style: TextStyle(color: b.muted)),
            ]),
            const SizedBox(height: 10),
            Row(
              children: [
                for (var i = 0; i < every; i++) ...[
                  if (i > 0) const SizedBox(width: 4),
                  Expanded(
                    child: Container(
                      height: 10,
                      decoration: BoxDecoration(
                        color: i < done ? b.green : b.surface2,
                        borderRadius: BorderRadius.circular(5),
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 10),
            Text.rich(TextSpan(children: [
              const TextSpan(text: 'فاضل '),
              TextSpan(
                  text: '$left ${left == 1 ? 'صديق' : 'أصدقاء'}',
                  style: const TextStyle(fontWeight: FontWeight.w800)),
              const TextSpan(text: ' وتاخد '),
              TextSpan(
                  text: '+$amount نقاط إضافية',
                  style: TextStyle(fontWeight: FontWeight.w800, color: b.green)),
              const TextSpan(text: '، فوق النقطة اللي بتاخدها عن كل واحد.'),
            ])),
          ],
        ),
      ),
    );
  }

  Widget _stat(BuildContext context, String value, String label) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Column(
          children: [
            Text(value, style: theme.textTheme.headlineMedium),
            Text(label, style: theme.textTheme.bodySmall),
          ],
        ),
      ),
    );
  }

  /// {every_n: 10, type: daily_searches, amount: 10} -> Arabic sentence.
  static String _rewardText(Map<String, dynamic> r) {
    final every = (r['every_n'] as num?)?.toInt() ?? 1;
    final amount = (r['amount'] as num?)?.toInt() ?? 0;
    final what = r['type'] == 'points' ? 'نقطة' : 'بحث إضافي في اليوم';
    return every == 1
        ? '$amount $what لكل صديق يشترك'
        : '$amount $what لكل $every أصدقاء يشتركوا';
  }
}
