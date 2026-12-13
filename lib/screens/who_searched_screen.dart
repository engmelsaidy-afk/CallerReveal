import 'package:flutter/material.dart';

import '../api.dart';

/// Who looked up my number. Free for Pro; otherwise asks before spending points.
class WhoSearchedScreen extends StatefulWidget {
  const WhoSearchedScreen({super.key, required this.me});

  final Map<String, dynamic> me;

  @override
  State<WhoSearchedScreen> createState() => _WhoSearchedScreenState();
}

class _WhoSearchedScreenState extends State<WhoSearchedScreen> {
  List<Map<String, dynamic>>? _list;
  int? _days;
  bool _busy = false;
  String? _error;
  late int _points = (widget.me['points'] as num?)?.toInt() ?? 0;

  bool get _free =>
      ((widget.me['pro_features'] as List?) ?? const []).contains('who_searched');
  int get _cost => ((widget.me['costs'] as Map?)?['who_searched'] as num?)?.toInt() ?? 1;

  @override
  void initState() {
    super.initState();
    if (_free) _load();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = await Api.whoSearched();
      setState(() {
        _list = ((res['searches'] as List?) ?? const [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
        _days = (res['days'] as num?)?.toInt();
        _points = (res['points'] as num?)?.toInt() ?? _points;
      });
    } on ApiError catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _when(String? iso) {
    final t = DateTime.tryParse(iso ?? '')?.toLocal();
    if (t == null) return '';
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 60) return 'من ${d.inMinutes < 1 ? 1 : d.inMinutes} دقيقة';
    if (d.inHours < 24) return 'من ${d.inHours} ساعة';
    return 'من ${d.inDays} يوم';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('مين بحث عن رقمي')),
      body: _list == null
          ? ListView(
              padding: const EdgeInsets.all(24),
              children: [
                const Icon(Icons.visibility, size: 64),
                const SizedBox(height: 16),
                Text(
                  _free
                      ? 'بنجيب القايمة...'
                      : 'اعرف أسامي الناس اللي دوّروا على رقمك.\n'
                          'العرض ده بـ $_cost ${_cost == 1 ? 'نقطة' : 'نقاط'}، ومعاك $_points نقطة.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),
                if (!_free)
                  FilledButton(
                    onPressed: _busy ? null : _load,
                    child: _busy
                        ? const SizedBox(
                            height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : Text('اعرض (بـ $_cost ${_cost == 1 ? 'نقطة' : 'نقاط'})'),
                  )
                else if (_busy)
                  const Center(child: CircularProgressIndicator()),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(_error!,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: theme.colorScheme.error)),
                ],
                const SizedBox(height: 16),
                Text('مشتركين Pro بيشوفوا القايمة دي ببلاش.',
                    textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
              ],
            )
          : _list!.isEmpty
              ? Center(
                  child: Text('محدش دوّر على رقمك في آخر ${_days ?? 30} يوم.'),
                )
              : ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text('آخر ${_days ?? 30} يوم · ${_list!.length} شخص',
                          style: theme.textTheme.bodySmall),
                    ),
                    for (final s in _list!)
                      Card(
                        child: ListTile(
                          leading: Icon(s['private'] == true ? Icons.visibility_off : Icons.person),
                          title: Text(s['private'] == true
                              ? 'مستخدم مخفي (Pro)'
                              : (s['name'] as String? ?? 'مستخدم')),
                          subtitle: Text(_when(s['at'] as String?)),
                          trailing: s['pro'] == true ? const Chip(label: Text('PRO')) : null,
                        ),
                      ),
                  ],
                ),
    );
  }
}
