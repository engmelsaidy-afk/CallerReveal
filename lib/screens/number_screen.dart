import 'package:flutter/material.dart';

import '../api.dart';
import '../phone_utils.dart';
import 'blocks_screen.dart';

const _confidenceLabels = {
  'verified': 'موثّق',
  'owner_confirmed': 'اسم صاحب الرقم، ومؤكد',
  'owner': 'اختاره صاحب الرقم',
  'likely': 'أدق اسم حسب المستخدمين',
  'unconfirmed': 'غير مؤكد',
  'disputed': 'عليه اعتراض، قيد المراجعة',
};

const _reasonLabels = {
  'sales': 'مبيعات وتسويق',
  'fraud': 'احتيال',
  'harassment': 'إزعاج',
  'robocall': 'مكالمة آلية',
  'other': 'سبب تاني',
};

/// Result of a number search: shown name, every name people use for it
/// (vote correct / wrong / most accurate), spam info and actions.
class NumberScreen extends StatefulWidget {
  const NumberScreen({super.key, required this.e164, required this.result, this.addName = false});

  final String e164;
  final Map<String, dynamic> result;

  /// Opened from "who called you? add the name": open the name box right away.
  final bool addName;

  @override
  State<NumberScreen> createState() => _NumberScreenState();
}

class _NumberScreenState extends State<NumberScreen> {
  late Map<String, dynamic> r = Map.of(widget.result);
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (widget.addName) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _suggestName();
      });
    }
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  /// Runs a server call that returns the updated number, and shows it.
  Future<bool> _update(Future<Map<String, dynamic>> Function() call, {String? done}) async {
    setState(() => _busy = true);
    try {
      final res = await call();
      if (!mounted) return true;
      setState(() {
        for (final key in ['best_name', 'confidence', 'names', 'spam_score', 'spam_reason',
            'spam_reports', 'has_data', 'blocked', 'photo_url', 'owner_is_pro', 'my_report']) {
          if (res.containsKey(key)) r[key] = res[key];
        }
      });
      if (done != null) _snack(done);
      return true;
    } on ApiError catch (e) {
      _snack(e.message);
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _report(String reason) async {
    final ok = await _update(
      () => Api.report(widget.e164, reason),
      done: reason == 'safe' ? 'شكرًا، اتسجلت إن المكالمة مفيدة.' : 'شكرًا، البلاغ اتسجل.',
    );
    if (ok && mounted) setState(() => r['has_data'] = true);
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
        title: const Text('أضف اسم'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('الاسم اللي إنت مسجّل بيه الرقم ده. هيظهر "غير مؤكد" لحد ما مستخدمين تانيين يأكدوه.'),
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
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('إضافة')),
        ],
      ),
    );
    if (name == null || name.trim().isEmpty) return;
    final ok =
        await _update(() => Api.suggestName(widget.e164, name), done: 'شكرًا، الاسم اتضاف.');
    if (ok && mounted) setState(() => r['has_data'] = true);
  }

  Future<void> _toggleBlock() async {
    if (r['blocked'] == true) {
      if (await _update(() => Api.unblock(widget.e164), done: 'الرقم اتفك حظره.')) {
        setState(() => r['blocked'] = false);
      }
      return;
    }
    final reason = await pickBlockReason(context);
    if (reason == null) return;
    if (await _update(() => Api.block(widget.e164, reason), done: 'الرقم اتحظر.')) {
      setState(() => r['blocked'] = true);
    }
  }

  Future<void> _reportPhoto() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('بلّغ عن الصورة'),
        content: const Text('الصورة دي غير لائقة؟ لو أكتر من مستخدم بلّغ، هتستخبى.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('بلّغ')),
        ],
      ),
    );
    if (ok == true) {
      await _update(() => Api.reportPhoto(widget.e164), done: 'شكرًا، البلاغ اتسجل.');
    }
  }

  void _vote(Map<String, dynamic> n, String vote) {
    final mine = (n['my_vote'] as num?)?.toInt();
    // Tapping the same choice again clears it.
    final send = (vote == 'correct' && mine == 1) || (vote == 'wrong' && mine == -1) ? 'none' : vote;
    _update(() => Api.voteName((n['id'] as num).toInt(), send));
  }

  void _best(Map<String, dynamic> n) {
    if (n['my_best'] == true) return;
    _update(() => Api.chooseBest(widget.e164, (n['id'] as num).toInt()),
        done: 'اخترت "${n['name']}" كأدق اسم.');
  }

  Widget _nameTile(Map<String, dynamic> n, bool canVote) {
    final theme = Theme.of(context);
    final myVote = (n['my_vote'] as num?)?.toInt();
    final myBest = n['my_best'] == true;
    final isOwner = n['is_owner'] == true;
    final confirmed = n['status'] == 'approved';

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(n['name'] as String, style: theme.textTheme.titleMedium),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      if (isOwner) _tag('صاحب الرقم', theme.colorScheme.primary),
                      _tag(confirmed ? 'مؤكد' : 'غير مؤكد',
                          confirmed ? Colors.green.shade700 : theme.colorScheme.outline),
                      Text('✓ ${n['correct']}   ✗ ${n['wrong']}   ★ ${n['best']}',
                          textDirection: TextDirection.ltr, style: theme.textTheme.bodySmall),
                    ],
                  ),
                ],
              ),
            ),
            if (canVote) ...[
              IconButton(
                tooltip: 'صح',
                onPressed: _busy ? null : () => _vote(n, 'correct'),
                icon: Icon(myVote == 1 ? Icons.check_circle : Icons.check_circle_outline,
                    color: myVote == 1 ? Colors.green.shade700 : null),
              ),
              IconButton(
                tooltip: 'غلط',
                onPressed: _busy ? null : () => _vote(n, 'wrong'),
                icon: Icon(myVote == -1 ? Icons.cancel : Icons.cancel_outlined,
                    color: myVote == -1 ? theme.colorScheme.error : null),
              ),
              IconButton(
                tooltip: 'الأدق',
                onPressed: _busy ? null : () => _best(n),
                icon: Icon(myBest ? Icons.star : Icons.star_border,
                    color: myBest ? Colors.amber.shade700 : null),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _tag(String text, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(text, style: TextStyle(color: color, fontSize: 12)),
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final removed = r['removed'] == true;
    final name = r['best_name'] as String?;
    final score = (r['spam_score'] as num?)?.toInt() ?? 0;
    final reason = _reasonLabels[r['spam_reason']];
    final names = ((r['names'] as List?) ?? const [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    final isMine = r['is_mine'] == true;
    // No confirmed name yet: show the name most people marked ✓, labelled "unconfirmed".
    Map<String, dynamic>? top;
    if (name == null) {
      for (final n in names) {
        if (n['status'] == 'hidden') continue;
        final c = (n['correct'] as num?)?.toInt() ?? 0;
        if (top == null || c > ((top['correct'] as num?)?.toInt() ?? 0)) top = n;
      }
    }
    final shownName = name ?? top?['name'] as String?;
    final hasData = r['has_data'] != false;
    final blocked = r['blocked'] == true;
    final photo = r['photo_url'] as String?;
    final myReport = r['my_report'] as String?;
    final reported = myReport != null;
    final reportLabel = reported && myReport != 'safe'
        ? 'بلّغت إنه سبام (${_reasonLabels[myReport] ?? ''}) ✓'
        : 'بلّغ إنه سبام';

    final (Color color, String spamText) = score >= 60
        ? (theme.colorScheme.error, 'مُبلّغ عنه كسبام')
        : score >= 25
            ? (Colors.orange.shade700, 'مشبوه')
            : (Colors.green.shade700, 'مفيش بلاغات كتير');

    return Scaffold(
      appBar: AppBar(title: Text(displayNumber(widget.e164), textDirection: TextDirection.ltr)),
      body: ListView(
        padding: EdgeInsets.fromLTRB(20, 20, 20, 32 + MediaQuery.of(context).viewPadding.bottom),
        children: [
          if (removed)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Text('صاحب الرقم طلب إخفاء بياناته.'),
              ),
            )
          else if (!hasData) ...[
            const SizedBox(height: 24),
            Icon(Icons.person_search, size: 72, color: theme.colorScheme.outline),
            const SizedBox(height: 12),
            Text('مفيش بيانات للرقم ده',
                textAlign: TextAlign.center, style: theme.textTheme.headlineSmall),
            const SizedBox(height: 8),
            const Text(
              'محدش سجّل اسم أو بلّغ عن الرقم ده لسه. لو تعرفه، ساعد غيرك وأضف اسمه.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            OutlinedButton.icon(
              onPressed: _busy ? null : _suggestName,
              icon: Icon(Icons.person_add_alt, color: theme.colorScheme.primary),
              label: const Text('أضف اسم للرقم'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _busy || reported ? null : _pickReason,
              icon: Icon(Icons.report_outlined,
                  color: reported ? null : theme.colorScheme.error),
              label: Text(reportLabel),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _busy ? null : _toggleBlock,
              icon: Icon(blocked ? Icons.lock_open : Icons.block, color: Colors.orange.shade800),
              label: Text(blocked ? 'فك الحظر' : 'احظر الرقم'),
            ),
          ] else ...[
            Row(
              children: [
                GestureDetector(
                  onLongPress: photo != null && !isMine ? _reportPhoto : null,
                  child: CircleAvatar(
                    radius: 32,
                    backgroundImage: photo != null ? NetworkImage(photo) : null,
                    child: photo == null ? const Icon(Icons.person, size: 32) : null,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(shownName ?? 'اسم غير معروف',
                            style: theme.textTheme.headlineSmall?.copyWith(
                                color: name == null && shownName != null
                                    ? theme.colorScheme.onSurfaceVariant
                                    : null)),
                      ),
                      if (r['owner_is_pro'] == true) ...[
                        const SizedBox(width: 6),
                        const Chip(label: Text('PRO'), visualDensity: VisualDensity.compact),
                      ],
                    ],
                  ),
                ),
                if (photo != null && !isMine)
                  IconButton(
                    tooltip: 'بلّغ عن الصورة',
                    icon: const Icon(Icons.flag_outlined),
                    onPressed: _busy ? null : _reportPhoto,
                  ),
              ],
            ),
            if (blocked) ...[
              const SizedBox(height: 8),
              Text('🚫 إنت حاظر الرقم ده', style: TextStyle(color: theme.colorScheme.error)),
            ],
            const SizedBox(height: 6),
            Chip(
              avatar: Icon(r['confidence'] == 'disputed' ? Icons.report_problem_outlined : Icons.info_outline,
                  size: 18),
              label: Text(name == null && shownName != null
                  ? 'غير مؤكد · لسه محتاج تأكيد من مستخدمين'
                  : (_confidenceLabels[r['confidence']] ?? 'غير مؤكد')),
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
            const SizedBox(height: 20),
            Text('الأسماء المسجّلة للرقم ده', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              isMine
                  ? 'دي الأسماء اللي الناس مسجّلينك بيها.'
                  : 'علّم كل اسم صح ✓ أو غلط ✗، واختار نجمة ★ للاسم الأدق. ممكن أكتر من اسم يبقى صح.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            if (names.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text('مفيش أسماء لسه. كن أول واحد يضيف اسم.'),
              )
            else
              for (final n in names) _nameTile(n, !isMine),
            const SizedBox(height: 24),
            if (isMine)
              const Text('ده رقمك.', textAlign: TextAlign.center)
            else ...[
              OutlinedButton.icon(
                onPressed: _busy ? null : _suggestName,
                icon: Icon(Icons.person_add_alt, color: theme.colorScheme.primary),
                label: const Text('أضف اسم تاني للرقم'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy || reported ? null : _pickReason,
                icon: Icon(Icons.report_outlined,
                    color: reported ? null : theme.colorScheme.error),
                label: Text(reportLabel),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy ? null : _toggleBlock,
                icon: Icon(blocked ? Icons.lock_open : Icons.block, color: Colors.orange.shade800),
                label: Text(blocked ? 'فك الحظر' : 'احظر الرقم'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy || reported ? null : () => _report('safe'),
                icon: Icon(Icons.thumb_up_alt_outlined,
                    color: reported ? null : Colors.green.shade700),
                label: Text(myReport == 'safe' ? 'قلت إنها مكالمة مفيدة ✓' : 'مكالمة مفيدة، مش سبام'),
              ),
            ],
          ],
        ],
      ),
    );
  }
}
