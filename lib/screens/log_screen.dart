import 'package:flutter/material.dart';

import '../api.dart';
import '../config.dart';
import '../logger.dart';

/// Shows the diagnostic log and sends it to us when something goes wrong.
class LogScreen extends StatefulWidget {
  const LogScreen({super.key});

  @override
  State<LogScreen> createState() => _LogScreenState();
}

class _LogScreenState extends State<LogScreen> {
  String? _text;
  bool _busy = false;
  final _note = TextEditingController();

  @override
  void initState() {
    super.initState();
    Log.read().then((t) => mounted ? setState(() => _text = t) : null);
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    setState(() => _busy = true);
    try {
      await Log.send(_note.text.trim());
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('السجل اتبعت. شكرًا، هنشوفه ونحل المشكلة.')));
      Navigator.of(context).pop();
    } on ApiError catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lines = (_text ?? '').trim().split('\n').where((l) => l.isNotEmpty).toList().reversed.toList();
    return Scaffold(
      appBar: AppBar(title: const Text('سجل التشخيص')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: TextField(
              controller: _note,
              maxLength: 200,
              decoration: const InputDecoration(
                labelText: 'إيه المشكلة؟ (اختياري)',
                hintText: 'مثلًا: جالي اتصال الساعة 3 ومظهرش الاسم',
                border: OutlineInputBorder(),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: FilledButton.icon(
              onPressed: _busy || _text == null ? null : _send,
              icon: _busy
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.send),
              label: const Text('ابعت السجل'),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              '$appVersionLabel · آخر ${lines.length} حدث · الأرقام بتظهر بآخر 3 أرقام بس',
              style: theme.textTheme.bodySmall,
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _text == null
                ? const Center(child: CircularProgressIndicator())
                : lines.isEmpty
                    ? const Center(child: Text('السجل فاضي.'))
                    : ListView.builder(
                        padding: EdgeInsets.fromLTRB(12, 8, 12, 16 + MediaQuery.of(context).viewPadding.bottom),
                        itemCount: lines.length,
                        itemBuilder: (_, i) => Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Text(lines[i],
                              textDirection: TextDirection.ltr,
                              style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
                        ),
                      ),
          ),
        ],
      ),
    );
  }
}
