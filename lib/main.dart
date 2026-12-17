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

Future<void> main() => startApp();

/// [catchErrors] is false in the emulator test, which reports errors itself.
Future<void> startApp({bool catchErrors = true}) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (catchErrors) {
    // Unexpected errors go to the diagnostic log and are reported to the server.
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      Log.error(details.exception, details.stack);
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      Log.error(error, stack);
      return true;
    };
  }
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
  String _user = '';

  static String _userKey(Session? s) =>
      s == null ? '' : '${s.user.id}|${s.user.phone ?? ''}|${s.user.email ?? ''}';

  @override
  void initState() {
    super.initState();
    // Reload only when the account really changes. A token refresh (every hour, and when
    // the app comes back) must not rebuild the home screen: it was losing the number
    // the app was opened for ("add the name" after a call).
    _user = _userKey(_auth.currentSession);
    _sub = _auth.onAuthStateChange.listen((state) {
      final key = _userKey(state.session);
      if (key == _user) return;
      _user = key;
      if (mounted) setState(() => _me = null);
    });
  }

  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }

  // After an action, or pull to refresh: ask the server, not the copy on the phone.
  bool _force = false;
  void _reload() => setState(() {
        _me = null;
        _force = true;
      });

  @override
  Widget build(BuildContext context) {
    final session = _auth.currentSession;
    if (session == null) return const WelcomeScreen();
    // Signed in with Google but no phone yet: confirm it once.
    if ((session.user.phone ?? '').isEmpty) {
      return const PhoneScreen(mode: PhoneMode.linkGoogle);
    }

    if (_me == null) {
      _me = Api.me(force: _force);
      _force = false;
    }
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
