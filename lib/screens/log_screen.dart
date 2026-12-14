import 'package:flutter/material.dart';

import '../api.dart';
import '../logger.dart';

/// "Report a problem": the user writes what happened and presses send.
/// The diagnostic log goes with it in the background (the user doesn't see it).
class LogScreen extends StatefulWidget {
  const LogScreen({super.key});

  @override
  State<LogScreen> createState() => _LogScreenState();
}

class _LogScreenState extends State<LogScreen> {
  bool _busy = false;
  final _note = TextEditingController();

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
          const SnackBar(content: Text('البلاغ اتبعت. شكرًا، هنشوفه ونحل المشكلة.')));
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
    return Scaffold(
      appBar: AppBar(title: const Text('بلّغ عن مشكلة')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const Text('حصل إيه؟ اكتب باختصار، ومعاه الوقت لو تعرفه.'),
          const SizedBox(height: 12),
          TextField(
            controller: _note,
            maxLength: 200,
            maxLines: 4,
            minLines: 3,
            decoration: const InputDecoration(
              hintText: 'مثلًا: جالي اتصال الساعة 3 ومظهرش الاسم',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: _busy ? null : _send,
            icon: _busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.send),
            label: const Text('ابعت'),
          ),
          const SizedBox(height: 16),
          Text(
            'هيتبعت معاه معلومات تقنية تساعدنا نعرف السبب (نسخة التطبيق ونوع الموبايل وآخر الأحداث)، '
            'من غير أرقام كاملة.',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}
