import 'package:flutter/material.dart';

import '../native.dart';

/// Steps for other caller ID apps that can cover our card during a call:
/// Truecaller / Getcontact (turn off their popup or uninstall) and the phone app.
/// Each step gets a green check when done.
class OtherAppsSteps extends StatefulWidget {
  const OtherAppsSteps({super.key, this.firstNumber = 1});

  /// Number of the first step (they follow the permission steps).
  final int firstNumber;

  @override
  State<OtherAppsSteps> createState() => _OtherAppsStepsState();
}

class _App {
  _App(this.package, this.name, this.installed, this.closed);
  final String package, name;
  final bool installed, closed;
  bool get done => !installed || closed;
}

class _OtherAppsStepsState extends State<OtherAppsSteps> with WidgetsBindingObserver {
  static const _known = {'com.truecaller': 'Truecaller', 'app.source.getcontact': 'Getcontact'};

  List<_App> _apps = const [];
  String? _dialerName; // set when the phone app is Truecaller / Getcontact
  String? _askAbout; // package whose settings page was just opened

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load(ask: true);
  }

  Future<void> _load({bool ask = false}) async {
    final installed = {for (final a in await NativeCallerId.otherCallerApps()) a['package']!};
    final apps = <_App>[];
    for (final e in _known.entries) {
      final isIn = installed.contains(e.key);
      if (isIn) await NativeCallerId.setFlag('seen_${e.key}', true);
      // Show an app that was here before (uninstalled = done ✓), or is here now.
      if (isIn || await NativeCallerId.getFlag('seen_${e.key}')) {
        apps.add(_App(e.key, e.value, isIn, await NativeCallerId.getFlag('closed_${e.key}')));
      }
    }
    final dialer = await NativeCallerId.defaultDialer();
    if (!mounted) return;
    setState(() {
      _apps = apps;
      _dialerName = _known[dialer];
    });
    final pkg = _askAbout;
    if (ask && pkg != null) {
      _askAbout = null;
      final app = apps.where((a) => a.package == pkg).firstOrNull;
      if (app != null && !app.done) await _confirmClosed(app);
    }
  }

  // Android doesn't let us read another app's settings, so we ask.
  Future<void> _confirmClosed(_App app) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('قفلت نافذة ${app.name}؟'),
        content: Text('يعني قفلت المفتاح جنب ${app.name} في "الظهور فوق التطبيقات".'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('لسه')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('أيوه ✓')),
        ],
      ),
    );
    if (yes == true) {
      await NativeCallerId.setFlag('closed_${app.package}', true);
      _load();
    }
  }

  Widget _step(int n, String title, String body, bool done, List<Widget> actions) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              CircleAvatar(
                radius: 16,
                backgroundColor: done ? Colors.green : theme.colorScheme.primaryContainer,
                child: done ? const Icon(Icons.check, color: Colors.white, size: 18) : Text('$n'),
              ),
              const SizedBox(width: 12),
              Expanded(child: Text(title, style: theme.textTheme.titleMedium)),
            ]),
            const SizedBox(height: 6),
            Text(body, style: theme.textTheme.bodyMedium),
            if (!done && actions.isNotEmpty)
              Wrap(spacing: 8, alignment: WrapAlignment.end, children: actions),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    var n = widget.firstNumber;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final app in _apps)
          _step(
            n++,
            !app.installed
                ? '${app.name} اتمسح'
                : app.closed
                    ? 'نافذة ${app.name} مقفولة'
                    : 'اقفل نافذة ${app.name}',
            app.done
                ? 'تمام، مش هيغطي على نافذتنا.'
                : '${app.name} بيطلّع نافذته وقت المكالمة وممكن يغطي على نافذتنا. '
                    'دوس "اقفل نافذته": هتفتح صفحة "الظهور فوق التطبيقات"، '
                    'دوّر على ${app.name} واقفل المفتاح اللي جنبه، وارجع هنا.\n'
                    'أو امسحه خالص: دوس "امسحه" وبعدين "إلغاء التثبيت".',
            app.done,
            [
              TextButton(
                onPressed: () => NativeCallerId.openAppSettings(app.package),
                child: const Text('امسحه'),
              ),
              FilledButton(
                onPressed: () {
                  _askAbout = app.package;
                  NativeCallerId.openOverlayList(app.package);
                },
                child: const Text('اقفل نافذته'),
              ),
            ],
          ),
        _step(
          n++,
          _dialerName == null ? 'تطبيق الاتصال مظبوط' : 'غيّر تطبيق الاتصال',
          _dialerName == null
              ? 'تطبيق الاتصال عندك مش بيغطي على نافذتنا.'
              : 'تطبيق الاتصال عندك دلوقتي $_dialerName، وشاشته بتغطي على نافذتنا وقت المكالمة. '
                  'دوس "غيّره": هتفتح "التطبيقات الافتراضية"، اختار "تطبيق الهاتف" '
                  'وخليه تطبيق الهاتف الأصلي (سامسونج أو جوجل)، وارجع هنا.',
          _dialerName == null,
          [
            FilledButton(
              onPressed: NativeCallerId.openDefaultApps,
              child: const Text('غيّره'),
            ),
          ],
        ),
      ],
    );
  }
}
