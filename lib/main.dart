import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'api.dart';
import 'brand.dart';
import 'config.dart';
import 'logger.dart';
import 'screens/home_screen.dart';
import 'screens/name_screen.dart';
import 'screens/phone_screen.dart';
import 'screens/welcome_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Unexpected errors go to the diagnostic log and are reported to the server.
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    Log.error(details.exception, details.stack);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    Log.error(error, stack);
    return true;
  };
  Log.add('app start $appBuildInfo');
  if (supabaseUrl.isNotEmpty && supabaseKey.isNotEmpty) {
    await Supabase.initialize(url: supabaseUrl, anonKey: supabaseKey);
  }
  // Cairo font license (shown in the app's licenses page).
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(['Cairo font'], await rootBundle.loadString('fonts/OFL.txt'));
  });
  await AppTheme.load();
  runApp(const CallerRevealApp());
  // The server can switch the look (app_theme: dark | light | system).
  Api.appInfo().then((i) => AppTheme.setServer(i['app_theme'])).catchError((_) {});
}

class CallerRevealApp extends StatelessWidget {
  const CallerRevealApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: AppTheme.mode,
      builder: (context, mode, _) => MaterialApp(
      title: 'CallerReveal',
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      themeMode: mode,
      theme: Brand.light.theme(Brightness.light),
      darkTheme: Brand.dark.theme(Brightness.dark),
      home: supabaseUrl.isEmpty || supabaseKey.isEmpty
          ? const _MissingConfig()
          : const AuthGate(),
    ),
    );
  }
}

/// Sends the user to sign-in, name setup or home depending on their state.
class AuthGate extends StatefulWidget {
  const AuthGate({super.key});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  final _auth = Supabase.instance.client.auth;
  Future<Map<String, dynamic>>? _me;
  late final StreamSubscription<AuthState> _sub;

  @override
  void initState() {
    super.initState();
    _sub = _auth.onAuthStateChange.listen((_) {
      if (mounted) setState(() => _me = null);
    });
  }

  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }

  void _reload() => setState(() => _me = null);

  @override
  Widget build(BuildContext context) {
    final session = _auth.currentSession;
    if (session == null) return const WelcomeScreen();
    // Signed in with Google but no phone yet: confirm it once.
    if ((session.user.phone ?? '').isEmpty) {
      return const PhoneScreen(mode: PhoneMode.linkGoogle);
    }

    _me ??= Api.me();
    return FutureBuilder<Map<String, dynamic>>(
      future: _me,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const Scaffold(body: Center(child: CircularProgressIndicator()));
        }
        if (snap.hasError) {
          final err = snap.error;
          if (err is ApiError && err.code == 'not_signed_in') {
            WidgetsBinding.instance.addPostFrameCallback((_) => _auth.signOut());
            return const Scaffold(body: Center(child: CircularProgressIndicator()));
          }
          return Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(err is ApiError ? err.message : 'حصل خطأ'),
                  const SizedBox(height: 12),
                  FilledButton(onPressed: _reload, child: const Text('حاول تاني')),
                ],
              ),
            ),
          );
        }
        final me = snap.data!;
        AppTheme.setServer(me['app_theme']);
        AppInfo.update(me);
        if (me['display_name'] == null) {
          AuthNotice.fromSignup = false;
          return NameScreen(onDone: _reload);
        }
        return HomeScreen(me: me, onChanged: _reload);
      },
    );
  }
}

class _MissingConfig extends StatelessWidget {
  const _MissingConfig();

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      body: Padding(
        padding: EdgeInsets.all(24),
        child: Center(
          child: Text(
            'إعدادات Supabase ناقصة.\nضيف SUPABASE_URL و SUPABASE_ANON_KEY في GitHub Secrets وابني التطبيق تاني.',
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );
  }
}
