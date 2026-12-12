import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../api.dart';
import '../phone_utils.dart';
import 'invite_screen.dart';
import 'name_screen.dart';
import 'number_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.me, required this.onChanged});

  final Map<String, dynamic> me;
  final VoidCallback onChanged;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _number = TextEditingController();
  late int? _left = widget.me['searches_left'] as int?;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _number.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final e164 = toE164(_number.text);
    if (e164 == null) {
      setState(() => _error = 'الرقم مش صحيح.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await Api.search(e164);
      if (result['searches_left'] is int) _left = result['searches_left'] as int;
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => NumberScreen(e164: e164, result: result),
      ));
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _editName() {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (ctx) => NameScreen(
        current: widget.me['display_name'] as String?,
        onDone: () {
          Navigator.of(ctx).pop();
          widget.onChanged();
        },
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('CallerReveal'),
        actions: [
          PopupMenuButton<String>(
            onSelected: (v) {
              if (v == 'name') _editName();
              if (v == 'out') Supabase.instance.client.auth.signOut();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'name', child: Text('تغيير اسمي')),
              PopupMenuItem(value: 'out', child: Text('تسجيل خروج')),
            ],
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text('أهلًا ${widget.me['display_name']}', style: theme.textTheme.titleLarge),
          const SizedBox(height: 24),
          TextField(
            controller: _number,
            keyboardType: TextInputType.phone,
            textDirection: TextDirection.ltr,
            decoration: InputDecoration(
              labelText: 'دوّر على رقم',
              hintText: '01001234567',
              border: const OutlineInputBorder(),
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _busy
                  ? const Padding(
                      padding: EdgeInsets.all(12),
                      child: SizedBox(
                          height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                    )
                  : IconButton(icon: const Icon(Icons.arrow_forward), onPressed: _search),
            ),
            onSubmitted: (_) => _busy ? null : _search(),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
          ],
          const SizedBox(height: 8),
          if (_left != null)
            Text('باقي ليك ${_left! < 0 ? 0 : _left} بحث النهارده',
                style: theme.textTheme.bodySmall),
          const SizedBox(height: 32),
          if (widget.me['referral'] is Map)
            Card(
              child: ListTile(
                leading: const Icon(Icons.group_add),
                title: const Text('ادعي أصحابك'),
                subtitle: Text(
                    '${(widget.me['referral'] as Map)['joined'] ?? 0} صديق اشترك · '
                    '${(widget.me['referral'] as Map)['points'] ?? 0} نقطة'),
                trailing: const Icon(Icons.chevron_left),
                onTap: () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => InviteScreen(
                    referral: Map<String, dynamic>.from(widget.me['referral'] as Map),
                  ),
                )),
              ),
            ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('اكسب بحث إضافي', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 8),
                  const Text(
                    'صوّت على أسماء الأرقام، ولما الاسم اللي أكدته يتأكد من مستخدمين تانيين، بتاخد بحث زيادة في اليوم.',
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: ListTile(
              leading: const Icon(Icons.phone_in_talk),
              title: const Text('تمييز المتصل'),
              subtitle: const Text('قريبًا: الاسم والتحذير هيظهروا وقت المكالمة.'),
            ),
          ),
        ],
      ),
    );
  }
}
