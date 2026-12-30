import 'package:flutter/material.dart';

import '../api.dart';
import '../native.dart';
import '../brand.dart';
import '../phone_utils.dart';
import '../vote_store.dart';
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
  const NumberScreen(
      {super.key, required this.e164, required this.result, this.addName = false, this.nameHint});

  final String e164;
  final Map<String, dynamic> result;

  /// Opened from "who called you? add the name": open the name box right away.
  final bool addName;

  /// Text to start the add-name box with (the name the mobile network sent).
  final String? nameHint;

  @override
  State<NumberScreen> createState() => _NumberScreenState();
}

class _NumberScreenState extends State<NumberScreen> {
  late Map<String, dynamic> r = Map.of(widget.result);
  bool _busy = false;
  // My votes remembered on the phone (the server forgets them once a name is confirmed).
  Map<String, int> _localVotes = {};

  @override
  void initState() {
    super.initState();
    VoteStore.read().then((v) {
      if (mounted) setState(() => _localVotes = v);
    });
    if (widget.addName) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _suggestName(initial: widget.nameHint);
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
      // The caller ID card should show this change on the next call (not the copy on the phone).
      NativeCallerId.forgetCaller(widget.e164);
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

  Future<void> _suggestName({String? initial}) async {
    final ctrl = TextEditingController(text: initial ?? '');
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

  int? _myVote(Map<String, dynamic> n) =>
      (n['my_vote'] as num?)?.toInt() ?? _localVotes['${n['id']}'];

  Future<void> _vote(Map<String, dynamic> n, String vote) async {
    final id = (n['id'] as num).toInt();
    final mine = _myVote(n);
    // Tapping the same choice again clears it.
    final send = (vote == 'correct' && mine == 1) || (vote == 'wrong' && mine == -1) ? 'none' : vote;
    if (await _update(() => Api.voteName(id, send))) {
      final v = send == 'correct' ? 1 : send == 'wrong' ? -1 : 0;
      await VoteStore.save(id, v);
      if (!mounted) return;
      setState(() {
        if (v == 0) {
          _localVotes.remove('$id');
        } else {
          _localVotes['$id'] = v;
        }
      });
    }
  }

  Future<void> _best(Map<String, dynamic> n) async {
    if (n['my_best'] == true) return;
    final id = (n['id'] as num).toInt();
    if (await _update(() => Api.chooseBest(widget.e164, id), done: 'اخترت "${n['name']}" كأدق اسم.')) {
      await VoteStore.save(id, 1);
      if (mounted) setState(() => _localVotes['$id'] = 1);
    }
  }

  Widget _voteButton(String label, bool on, Color color, Color onColor, VoidCallback? tap) {
    final b = Brand.of(context);
    return Expanded(
      child: SizedBox(
        height: 44,
        child: on
            ? FilledButton(
                onPressed: tap,
                style: FilledButton.styleFrom(
                    backgroundColor: color, foregroundColor: onColor, padding: EdgeInsets.zero),
                child: Text(label),
              )
            : OutlinedButton(
                onPressed: tap,
                style: OutlinedButton.styleFrom(
                    foregroundColor: b.text, side: BorderSide(color: b.border), padding: EdgeInsets.zero),
                child: Text(label),
              ),
      ),
    );
  }

  Widget _nameTile(Map<String, dynamic> n, bool canVote) {
    final b = Brand.of(context);
    final theme = Theme.of(context);
    final myVote = _myVote(n);
    final myBest = n['my_best'] == true;
    final isOwner = n['is_owner'] == true;
    final confirmed = n['status'] == 'approved';
    final pts = AppInfo.pointsPerConfirm;

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(n['name'] as String,
                      style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                ),
                Text('رصيد ${n['score'] ?? n['correct']} · ★ ${n['best']}',
                    style: TextStyle(fontSize: 12, color: b.muted)),
              ],
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                if (isOwner) _tag('صاحب الرقم', b.accent),
                _tag(confirmed ? 'مؤكد' : 'غير مؤكد', confirmed ? b.green : b.muted),
              ],
            ),
            if (canVote) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  _voteButton('✓ صح', myVote == 1, b.green, theme.colorScheme.onSecondary,
                      _busy ? null : () => _vote(n, 'correct')),
                  const SizedBox(width: 6),
                  _voteButton('✗ غلط', myVote == -1, b.red, Colors.white,
                      _busy ? null : () => _vote(n, 'wrong')),
                  const SizedBox(width: 6),
                  _voteButton('★ الأدق', myBest, b.accent, b.onAccent, _busy ? null : () => _best(n)),
                ],
              ),
              if (myVote == 1) ...[
                const SizedBox(height: 8),
                Row(children: [
                  Icon(confirmed ? Icons.check_circle : Icons.hourglass_top, size: 16, color: b.green),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      confirmed
                          ? 'الاسم اتأكد، وكسبت +$pts نقطة على اختيارك.'
                          : 'لو الاسم ده اتأكد، هتكسب +$pts نقطة.',
                      style: TextStyle(fontSize: 12, color: b.green),
                    ),
                  ),
                ]),
              ],
            ],
          ],
        ),
      ),
    );
  }

  /// 2.0 -> "2 مكالمة في اليوم", 0.4 -> "حوالي 3 مكالمات في الأسبوع".
  static String _avgText(double perDay) {
    if (perDay <= 0) return 'مفيش مكالمات متسجلة الشهر ده (من مستخدمينا)';
    if (perDay >= 1) {
      final v = perDay == perDay.roundToDouble() ? perDay.toInt().toString() : perDay.toStringAsFixed(1);
      return '$v مكالمة في اليوم (من مستخدمينا)';
    }
    final week = (perDay * 7).round();
    if (week >= 1) return 'حوالي $week ${week == 1 ? 'مكالمة' : week <= 10 ? 'مكالمات' : 'مكالمة'} في الأسبوع (من مستخدمينا)';
    return 'أقل من مكالمة في الأسبوع (من مستخدمينا)';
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
            ? (Brand.of(context).amber, 'مشبوه')
            : (Brand.of(context).green, 'مفيش بلاغات كتير');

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
              icon: Icon(blocked ? Icons.lock_open : Icons.block, color: Brand.of(context).amber),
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
                subtitle: Text(_avgText((r['avg_calls_per_day'] as num?)?.toDouble() ?? 0)),
              ),
            ),
            const SizedBox(height: 20),
            Text('الأسماء المسجّلة للرقم ده', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            if (isMine)
              Text('دي الأسماء اللي الناس مسجّلينك بيها.', style: theme.textTheme.bodySmall)
            else
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: Brand.of(context).greenSoft,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(children: [
                  Container(
                    width: 34,
                    height: 34,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                        color: Brand.of(context).green, borderRadius: BorderRadius.circular(10)),
                    child: Text('+${AppInfo.pointsPerConfirm}',
                        style: TextStyle(
                            color: theme.colorScheme.onSecondary, fontWeight: FontWeight.w800)),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'علّم ✓ على الاسم الصح (ممكن أكتر من اسم)، و★ على الأدق. '
                      'لو الاسم اتأكد بعد كده، تكسب +${AppInfo.pointsPerConfirm} نقطة.',
                      style: TextStyle(color: Brand.of(context).onGreenSoft, fontSize: 13),
                    ),
                  ),
                ]),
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
                icon: Icon(blocked ? Icons.lock_open : Icons.block, color: Brand.of(context).amber),
                label: Text(blocked ? 'فك الحظر' : 'احظر الرقم'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy || reported ? null : () => _report('safe'),
                icon: Icon(Icons.thumb_up_alt_outlined,
                    color: reported ? null : Brand.of(context).green),
                label: Text(myReport == 'safe' ? 'قلت إنها مكالمة مفيدة ✓' : 'مكالمة مفيدة، مش سبام'),
              ),
            ],
          ],
        ],
      ),
    );
  }
}
