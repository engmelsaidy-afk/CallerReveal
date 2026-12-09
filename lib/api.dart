import 'package:supabase_flutter/supabase_flutter.dart';

/// Error from the server, with an Arabic message ready to show.
class ApiError implements Exception {
  ApiError(this.code, [this.extra = const {}]);
  final String code;
  final Map<String, dynamic> extra;

  String get message {
    switch (code) {
      case 'invalid_name':
        return 'الاسم لازم يكون من 2 لـ 40 حرف، ومش أرقام بس.';
      case 'blocked_name':
        return 'الاسم ده غير مسموح (أسماء البنوك والجهات الرسمية محجوزة للحسابات الموثقة).';
      case 'change_limit':
        return 'تقدر تغيّر اسمك مرة كل 30 يوم.';
      case 'limit_reached':
        return 'خلصت عمليات البحث النهارده. بلّغ عن أرقام أو اقترح أسماء علشان تاخد بحث إضافي.';
      case 'invalid_number':
        return 'الرقم مش صحيح.';
      case 'own_number':
        return 'ده رقمك أنت.';
      case 'not_signed_in':
        return 'لازم تسجل دخول تاني.';
      case 'network':
        return 'مفيش اتصال بالإنترنت.';
      default:
        return 'حصل خطأ، جرّب تاني.';
    }
  }

  @override
  String toString() => 'ApiError($code)';
}

/// All calls go through the 'api' Edge Function; the app never reads tables.
class Api {
  static Future<Map<String, dynamic>> _call(Map<String, dynamic> body) async {
    try {
      final res = await Supabase.instance.client.functions.invoke('api', body: body);
      final data = res.data;
      if (data is Map<String, dynamic>) {
        if (data['error'] is String) throw ApiError(data['error'] as String, data);
        return data;
      }
      throw ApiError('server_error');
    } on FunctionException catch (e) {
      final details = e.details;
      if (details is Map && details['error'] is String) {
        throw ApiError(details['error'] as String, Map<String, dynamic>.from(details));
      }
      throw ApiError(e.status == 401 ? 'not_signed_in' : 'server_error');
    } on ApiError {
      rethrow;
    } catch (_) {
      throw ApiError('network');
    }
  }

  static Future<Map<String, dynamic>> me() => _call({'action': 'me'});

  static Future<Map<String, dynamic>> setProfile(String name) =>
      _call({'action': 'set_profile', 'name': name});

  /// Manual search typed by the user (counts toward the daily limit).
  static Future<Map<String, dynamic>> search(String e164) =>
      _call({'action': 'search', 'number': e164});

  /// Lookup for an incoming call (no limit). Used by caller ID later.
  static Future<Map<String, dynamic>> lookup(String e164) =>
      _call({'action': 'lookup', 'number': e164});

  /// reason: sales | fraud | harassment | robocall | other | safe
  static Future<Map<String, dynamic>> report(String e164, String reason) =>
      _call({'action': 'report', 'number': e164, 'reason': reason});

  static Future<Map<String, dynamic>> suggestName(String e164, String name) =>
      _call({'action': 'label', 'number': e164, 'name': name});
}
