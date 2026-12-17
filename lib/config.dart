// Public project address and publishable key: safe to ship inside the app,
// because every request still has to pass the login check in the 'api' function.
// A build can override them with --dart-define (for example after moving servers).
const _envUrl = String.fromEnvironment('SUPABASE_URL');
const _envKey = String.fromEnvironment('SUPABASE_ANON_KEY');
const supabaseUrl =
    _envUrl == '' ? 'https://vrutawxzydhbpatliyvz.supabase.co' : _envUrl;
const supabaseKey =
    _envKey == '' ? 'sb_publishable_miIlifo_hfEbuciLCstY7w_IkvUwXug' : _envKey;

// Version shown in the app. Set by the build (VERSION file + build number).
const appVersion = String.fromEnvironment('APP_VERSION', defaultValue: 'dev');
const appBuild = String.fromEnvironment('APP_BUILD', defaultValue: '0');
const appIsTest = bool.fromEnvironment('APP_TEST', defaultValue: true);
// What users see. The build number stays internal (it goes with problem reports).
const appVersionLabel = 'نسخة $appVersion';
const appBuildInfo = '$appVersion build $appBuild${appIsTest ? ' test' : ''}';
