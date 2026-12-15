import 'package:flutter/material.dart';

import '../api.dart';
import 'invite_screen.dart';

/// First-time setup: the user picks the name shown when they call others.
class NameScreen extends StatefulWidget {
  const NameScreen({super.key, required this.onDone, this.current});

  final VoidCallback onDone;
  final String? current;

  @override
  State<NameScreen> createState() => _NameScreenState();
}

class _NameScreenState extends State<NameScreen> {
  late final _name = TextEditingController(text: widget.current ?? '');
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await Api.setProfile(_name.text, refCode: widget.current == null ? _code.text : null);
      // New account: the home screen offers "invite your friends" once.
      if (widget.current == null) InviteScreen.offerAfterSignup = true;
      widget.onDone();
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.current != null;
    return Scaffold(
      appBar: editing ? AppBar(title: const Text('تغيير الاسم')) : null,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            if (!editing) ...[
              const SizedBox(height: 48),
              Text('اسمك إيه؟',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.headlineMedium),
              const SizedBox(height: 8),
            ],
            const Text(
              'ده الاسم اللي هيظهر للناس لما تتصل بيهم. هيظهر على إنه "اختاره صاحب الرقم" '
              'لحد ما مستخدمين تانيين يأكدوه. تقدر تغيّره مرة كل 30 يوم.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            TextField(
              controller: _name,
              maxLength: 40,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(
                labelText: 'الاسم',
                border: OutlineInputBorder(),
                prefixIcon: Icon(Icons.person),
              ),
              onSubmitted: (_) => _save(),
            ),
            if (!editing) ...[
              const SizedBox(height: 8),
              TextField(
                controller: _code,
                maxLength: 6,
                textCapitalization: TextCapitalization.characters,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(
                  labelText: 'كود الدعوة (اختياري)',
                  helperText: 'لو صاحبك بعتلك كود، اكتبه هنا علشان ياخد مكافأته.',
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.card_giftcard),
                ),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _busy ? null : _save,
              child: _busy
                  ? const SizedBox(
                      height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('حفظ'),
            ),
          ],
        ),
      ),
    );
  }
}
