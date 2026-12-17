import 'package:flutter/material.dart';

import '../brand.dart';
import '../points_history.dart';

/// "My points history": kept on this phone only.
class PointsScreen extends StatelessWidget {
  const PointsScreen({super.key, required this.points});

  final int points;

  String _when(String iso) {
    final t = DateTime.tryParse(iso)?.toLocal();
    if (t == null) return '';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.day}/${t.month} · ${two(t.hour)}:${two(t.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final b = Brand.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('سجل نقاطي')),
      body: FutureBuilder<List<Map<String, dynamic>>>(
        future: PointsHistory.read(),
        builder: (context, snap) {
          final list = snap.data ?? const [];
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(color: b.greenSoft, borderRadius: BorderRadius.circular(14)),
                child: Text('رصيدك: $points نقطة',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: b.onGreenSoft)),
              ),
              const SizedBox(height: 8),
              Text('السجل محفوظ على الموبايل ده بس، ولو مسحت التطبيق بيتمسح. رصيدك نفسه محفوظ عندنا.',
                  textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: b.muted)),
              const SizedBox(height: 12),
              if (snap.connectionState == ConnectionState.done && list.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text('لسه مفيش حركة على نقاطك.', textAlign: TextAlign.center, style: TextStyle(color: b.muted)),
                ),
              for (final e in list)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: CircleAvatar(
                    backgroundColor: ((e['delta'] as num?) ?? 0) > 0 ? b.greenSoft : b.redSoft,
                    child: Icon(((e['delta'] as num?) ?? 0) > 0 ? Icons.add : Icons.remove,
                        color: ((e['delta'] as num?) ?? 0) > 0 ? b.green : b.red),
                  ),
                  title: Text(PointsHistory.label('${e['reason']}')),
                  subtitle: Text(_when('${e['at']}'), textDirection: TextDirection.ltr, textAlign: TextAlign.right),
                  trailing: Text(
                    '${((e['delta'] as num?) ?? 0) > 0 ? '+' : ''}${e['delta']}',
                    textDirection: TextDirection.ltr,
                    style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 16,
                        color: ((e['delta'] as num?) ?? 0) > 0 ? b.green : b.red),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
