import 'package:flutter/material.dart';

import '../api.dart';
import '../phone_utils.dart';

const blockReasons = {
  'sales': 'مبيعات وتسويق',
  'fraud': 'احتيال',
  'harassment': 'إزعاج',
  'robocall': 'مكالمة آلية',
  'other': 'سبب تاني',
};

/// Asks why the number is blocked. Returns the reason key, or null if cancelled.
Future<String?> pickBlockReason(BuildContext context) {
  return showModalBottomSheet<String>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const ListTile(title: Text('ليه عايز تحظر الرقم ده؟')),
          for (final e in blockReasons.entries)
            ListTile(
              leading: const Icon(Icons.block),
              title: Text(e.value),
              onTap: () => Navigator.pop(ctx, e.key),
            ),
        ],
      ),
    ),
  );
}

/// My blocked numbers, kept on the server.
class BlocksScreen extends StatefulWidget {
  const BlocksScreen({super.key});

  @override
  State<BlocksScreen> createState() => _BlocksScreenState();
}

class _BlocksScreenState extends State<BlocksScreen> {
  List<Map<String, dynamic>>? _list;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final res = await Api.blocks();
      setState(() {
        _error = null;
        _list = ((res['blocks'] as List?) ?? const [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
      });
    } on ApiError catch (e) {
      setState(() => _error = e.message);
    }
  }

  Future<void> _unblock(String number) async {
    try {
      await Api.unblock(number);
      setState(() => _list!.removeWhere((b) => b['number'] == number));
    } on ApiError catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  Future<void> _add() async {
    final ctrl = TextEditingController();
    final raw = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('احظر رقم'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: TextInputType.phone,
          textDirection: TextDirection.ltr,
          decoration: const InputDecoration(hintText: '01001234567'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('التالي')),
        ],
      ),
    );
    if (raw == null || !mounted) return;
    final e164 = toE164(raw);
    if (e164 == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('الرقم مش صحيح.')));
      return;
    }
    final reason = await pickBlockReason(context);
    if (reason == null) return;
    try {
      await Api.block(e164, reason);
      await _load();
    } on ApiError catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('الأرقام المحظورة')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _add,
        icon: const Icon(Icons.add),
        label: const Text('احظر رقم'),
      ),
      body: _error != null
          ? Center(child: Text(_error!))
          : _list == null
              ? const Center(child: CircularProgressIndicator())
              : _list!.isEmpty
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(24),
                        child: Text(
                          'مفيش أرقام محظورة.\nتقدر تحظر رقم من صفحته بعد ما تدوّر عليه، أو من الزرار تحت.',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    )
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 88),
                      children: [
                        for (final b in _list!)
                          Card(
                            child: ListTile(
                              leading: const Icon(Icons.block),
                              title: Text(displayNumber(b['number'] as String),
                                  textDirection: TextDirection.ltr,
                                  textAlign: TextAlign.right),
                              subtitle: Text(blockReasons[b['reason']] ?? ''),
                              trailing: TextButton(
                                onPressed: () => _unblock(b['number'] as String),
                                child: const Text('فك الحظر'),
                              ),
                            ),
                          ),
                        const Padding(
                          padding: EdgeInsets.all(8),
                          child: Text(
                            'المكالمات من الأرقام دي بتترفض لوحدها، لو مفعّل "تمييز المتصل وحظر المكالمات" من الصفحة الرئيسية.',
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ],
                    ),
    );
  }
}
