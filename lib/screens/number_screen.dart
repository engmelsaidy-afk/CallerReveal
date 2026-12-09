import 'package:flutter/material.dart';

import '../api.dart';
import '../phone_utils.dart';

const _confidenceLabels = {
  'verified': 'موثّق',
  'owner_confirmed': 'اسم صاحب الرقم، ومؤكد',
  'owner': 'اختاره صاحب الرقم',
  'likely': 'غالبًا (من مستخدمين)',
  'unconfirmed': 'غير مؤكد',
};

const _reasonLabels = {
  'sales': 'مبيعات وتسويق',
  'fraud': 'احتيال',
  'harassment': 'إزعاج',
  'robocall': 'مكالمة آلية',
  'other': 'سبب تاني',
};

/// Result of a number search, with report and suggest-name actions.
class NumberScreen extends StatefulWidget {
  const NumberScreen({super.key, required this.e164, required this.result});

  final String e164;
  final Map<String, dynamic> result;

  @override
  State<NumberScreen> createState() => _NumberScreenState();
}

class _NumberScreenState extends State<NumberScreen> {
  late Map<String, dynamic> r = Map.of(widget.result);
  bool _busy = false;

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _report(String reason) async {
    setState(() => _busy = true);
    try {
      final res = await Api.report(widget.e164, reason);
      if (!mounted) return;
      setState(() => r['spam_score'] = res['spam_score']);
      _snack(reason == 'safe' ? 'شكرًا، اتسجلت إن المكالمة مفيدة.' : 'شكرًا، البلاغ اتسجل.');
    } on ApiError catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickReason() async {
    final reason = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(title: Text('ليه الرقم ده سبام؟')),
            for (final e in _reasonLabels.entries)
              ListTile(title: Text(e.value), onTap: () => Navigator.pop(ctx, e.key)),
          ],
        ),
      ),
    );
    if (reason != null) await _report(reason);
  }

  Future<void> _suggestName() async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('اقترح اسم'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('الاسم هيفضل مخفي لحد ما مستخدمين تانيين يأكدوه.'),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              maxLength: 40,
              autofocus: true,
              decoration: const InputDecoration(hintText: 'مثلًا: صيدلية الشفاء'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('إرسال')),
        ],
      ),
    );
    if (name == null || name.trim().isEmpty) return;

    setState(() => _busy = true);
    try {
      final res = await Api.suggestName(widget.e164, name);
      _snack(res['approved'] == true
          ? 'الاسم اتأكد! خدت 5 عمليات بحث زيادة.'
          : 'شكرًا، الاسم هيظهر لما يتأكد.');
    } on ApiError catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final removed = r['removed'] == true;
    final name = r['best_name'] as String?;
    final score = (r['spam_score'] as num?)?.toInt() ?? 0;
    final reason = _reasonLabels[r['spam_reason']];
    final others = (r['other_names'] as List?)?.cast<String>() ?? const [];
    final isMine = r['is_mine'] == true;

    final (Color color, String spamText) = score >= 60
        ? (theme.colorScheme.error, 'مُبلّغ عنه كسبام')
        : score >= 25
            ? (Colors.orange.shade700, 'مشبوه')
            : (Colors.green.shade700, 'مفيش بلاغات كتير');

    return Scaffold(
      appBar: AppBar(title: Text(displayNumber(widget.e164), textDirection: TextDirection.ltr)),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          if (removed)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Text('صاحب الرقم طلب إخفاء بياناته.'),
              ),
            )
          else ...[
            Text(name ?? 'اسم غير معروف', style: theme.textTheme.headlineSmall),
            const SizedBox(height: 6),
            Chip(
              avatar: const Icon(Icons.info_outline, size: 18),
              label: Text(_confidenceLabels[r['confidence']] ?? 'غير مؤكد'),
            ),
            const SizedBox(height: 16),
            Card(
              color: color.withValues(alpha: 0.12),
              child: ListTile(
                leading: Icon(score >= 25 ? Icons.warning_amber : Icons.check_circle, color: color),
                title: Text(spamText, style: TextStyle(color: color, fontWeight: FontWeight.w600)),
                subtitle: Text([
                  'درجة السبام: $score من 100',
                  '${r['spam_reports'] ?? 0} بلاغ',
                  if (reason != null) 'السبب الأكثر: $reason',
                ].join(' · ')),
              ),
            ),
            Card(
              child: ListTile(
                leading: const Icon(Icons.call),
                title: const Text('متوسط المكالمات'),
                subtitle: Text('${r['avg_calls_per_day'] ?? 0} مكالمة في اليوم (من مستخدمينا)'),
              ),
            ),
            if (others.isNotEmpty)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.people_outline),
                  title: const Text('أسماء تانية للرقم'),
                  subtitle: Text(others.join('، ')),
                ),
              ),
            const SizedBox(height: 24),
            if (isMine)
              const Text('ده رقمك.', textAlign: TextAlign.center)
            else ...[
              FilledButton.icon(
                onPressed: _busy ? null : _pickReason,
                icon: const Icon(Icons.report),
                label: const Text('بلّغ إنه سبام'),
                style: FilledButton.styleFrom(backgroundColor: theme.colorScheme.error),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _report('safe'),
                icon: const Icon(Icons.thumb_up_alt_outlined),
                label: const Text('مكالمة مفيدة، مش سبام'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy ? null : _suggestName,
                icon: const Icon(Icons.edit),
                label: const Text('اقترح اسم للرقم ده'),
              ),
            ],
          ],
        ],
      ),
    );
  }
}
