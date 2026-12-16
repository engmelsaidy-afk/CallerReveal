import 'package:flutter/material.dart';

import '../api.dart';
import '../brand.dart';
import '../native.dart';
import '../phone_utils.dart';
import 'number_screen.dart';

/// The calls CallerReveal checked (numbers that aren't in the contacts), newest first.
/// Kept only on this phone.
class CallsScreen extends StatefulWidget {
  const CallsScreen({super.key});

  @override
  State<CallsScreen> createState() => CallsScreenState();
}

class CallsScreenState extends State<CallsScreen> with WidgetsBindingObserver {
  List<Map<String, dynamic>>? _calls;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    reload();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) reload();
  }

  Future<void> reload() async {
    final calls = await NativeCallerId.callHistory();
    if (mounted) setState(() => _calls = calls);
  }

  Future<void> _open(Map<String, dynamic> c, {bool addName = false}) async {
    final number = c['number'] as String? ?? '';
    if (number.isEmpty) return;
    Map<String, dynamic> result;
    try {
      result = await Api.view(number);
    } on ApiError catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      return;
    }
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => NumberScreen(
        e164: number,
        result: result,
        addName: addName,
        // For an unknown caller, "name" is what the mobile network sent (if anything).
        nameHint: (c['name'] as String?)?.isNotEmpty == true &&
                (c['kind'] == 'no_internet' || c['kind'] == 'unknown')
            ? c['name'] as String
            : null,
      ),
    ));
    NativeCallerId.syncBlocked();
  }

  Future<void> _clear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تمسح السجل؟'),
        content: const Text('السجل ده على موبايلك بس، ومسحه مش بيغيّر أي حاجة تانية.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('لأ')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('امسح')),
        ],
      ),
    );
    if (ok != true) return;
    await NativeCallerId.clearHistory();
    reload();
  }

  static String _time(int ms) {
    final t = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final hm = '${t.hour % 12 == 0 ? 12 : t.hour % 12}:${two(t.minute)} ${t.hour < 12 ? 'ص' : 'م'}';
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(t.year, t.month, t.day);
    if (day == today) return 'النهارده $hm';
    if (day == today.subtract(const Duration(days: 1))) return 'امبارح $hm';
    return '${t.day}/${t.month} $hm';
  }

  @override
  Widget build(BuildContext context) {
    final b = Brand.of(context);
    final calls = _calls;
    return Scaffold(
      appBar: AppBar(
        title: const Text('المكالمات'),
        actions: [
          if (calls != null && calls.isNotEmpty)
            IconButton(tooltip: 'امسح السجل', onPressed: _clear, icon: const Icon(Icons.delete_outline)),
        ],
      ),
      body: calls == null
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: reload,
              child: calls.isEmpty
                  ? ListView(
                      padding: const EdgeInsets.all(32),
                      children: [
                        Icon(Icons.call_received, size: 64, color: b.muted),
                        const SizedBox(height: 12),
                        const Text('لسه مفيش مكالمات', textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 8),
                        Text(
                          'هنا هتلاقي المكالمات اللي جاتلك من أرقام مش متسجلة عندك، '
                          'وتقدر تضيف اسمها أو تبلّغ عنها أو تحظرها.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: b.muted),
                        ),
                      ],
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
                      itemCount: calls.length + 1,
                      itemBuilder: (context, i) {
                        if (i == calls.length) {
                          return Padding(
                            padding: const EdgeInsets.all(16),
                            child: Text(
                              'المكالمات من الأرقام المتسجلة في الأسماء عندك مش بتظهر هنا.',
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 12, color: b.muted),
                            ),
                          );
                        }
                        return _row(calls[i]);
                      },
                    ),
            ),
    );
  }

  Widget _row(Map<String, dynamic> c) {
    final b = Brand.of(context);
    final number = c['number'] as String? ?? '';
    final name = (c['name'] as String?)?.trim() ?? '';
    final kind = c['kind'] as String? ?? 'unknown';
    final (IconData icon, Color color, Color bg, String label) = switch (kind) {
      'spam' => (Icons.report, b.red, b.redSoft, 'سبام'),
      'suspicious' => (Icons.warning_amber, b.amber, b.surface2, 'مشبوه'),
      'confirmed' => (Icons.verified, b.green, b.greenSoft, 'مؤكد'),
      'unconfirmed' => (Icons.person_outline, b.muted, b.surface2, 'غير مؤكد'),
      'blocked' => (Icons.block, b.red, b.redSoft, 'اتحظرت'),
      'hidden' => (Icons.visibility_off, b.muted, b.surface2, 'رقم مخفي'),
      'no_internet' => (Icons.wifi_off, b.amber, b.surface2, 'مفيش نت وقتها'),
      _ => (Icons.help_outline, b.muted, b.surface2, 'مش معروف'),
    };
    final title = kind == 'hidden'
        ? 'رقم مخفي'
        : name.isNotEmpty && kind != 'no_internet' && kind != 'unknown'
            ? name
            : ltr(displayNumber(number));
    final canAdd = number.isNotEmpty && (kind == 'unknown' || kind == 'no_internet' || kind == 'unconfirmed');
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: number.isEmpty ? null : () => _open(c),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
                child: Icon(icon, color: color, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                    Text(
                      [
                        if (title != ltr(displayNumber(number)) && number.isNotEmpty) ltr(displayNumber(number)),
                        label,
                        _time((c['time'] as num?)?.toInt() ?? 0),
                      ].join(' · '),
                      style: TextStyle(fontSize: 12, color: b.muted),
                    ),
                  ],
                ),
              ),
              if (canAdd)
                TextButton(
                  onPressed: () => _open(c, addName: true),
                  child: const Text('أضف اسمه'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
