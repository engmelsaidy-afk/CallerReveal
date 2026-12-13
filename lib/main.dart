import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'api.dart';
import 'screens/home_screen.dart';
import 'screens/name_screen.dart';
import 'screens/phone_screen.dart';

// Public project address and publishable key: safe to ship inside the app,
// because every request still has to pass the login check in the 'api' function.
// A build can override them with --dart-define (for example after moving servers).
const _envUrl = String.fromEnvironment('SUPABASE_URL');
const _envKey = String.fromEnvironment('SUPABASE_ANON_KEY');
const supabaseUrl =
    _envUrl == '' ? 'https://vrutawxzydhbpatliyvz.supabase.co' : _envUrl;
const supabaseKey =
    _envKey == '' ? 'sb_publishable_miIlifo_hfEbuciLCstY7w_IkvUwXug' : _envKey;

// Google sign-in: the 'Web application' OAuth client (public, not a secret).
const googleWebClientId =
    '390007922115-86abbrdllkfb2ktfnmleui5a5fn2msfn.apps.googleusercontent.com';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (supabaseUrl.isNotEmpty && supabaseKey.isNotEmpty) {
    await Supabase.initialize(url: supabaseUrl, anonKey: supabaseKey);
  }
  runApp(const CallerRevealApp());
}

class CallerRevealApp extends StatelessWidget {
  const CallerRevealApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'CallerReveal',
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF1565C0),
        useMaterial3: true,
      ),
      darkTheme: ThemeData(
        colorSchemeSeed: const Color(0xFF1565C0),
        brightness: Brightness.dark,
        useMaterial3: true,
      ),
      home: supabaseUrl.isEmpty || supabaseKey.isEmpty
          ? const _MissingConfig()
          : const AuthGate(),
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
    if (_auth.currentSession == null) return const PhoneScreen();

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
        if (me['display_name'] == null) return NameScreen(onDone: _reload);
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
