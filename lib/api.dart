import 'dart:convert';

import 'package:supabase_flutter/supabase_flutter.dart';

import 'logger.dart';
import 'native.dart';
import 'points_history.dart';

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
        return 'خلصت عمليات البحث المجانية النهارده.';
      case 'not_enough_points':
        return 'نقاطك مش كفاية. ادعي أصحابك علشان تكسب نقاط.';
      case 'pro_only':
        return 'الميزة دي لمشتركين Pro بس.';
      case 'code_already_used':
        return 'إنت دخلت كود دعوة قبل كده.';
      case 'code_too_late':
        return 'مدة إدخال كود الدعوة خلصت.';
      case 'image_too_big':
        return 'الصورة كبيرة. اختار صورة أصغر.';
      case 'bad_image':
        return 'الصورة لازم تكون JPG أو PNG أو WEBP.';
      case 'already_reported':
        return 'إنت بلّغت عن الرقم ده قبل كده.';
      case 'ads_limit':
        return 'خلصت إعلانات النقاط النهارده. ارجع بكرة.';
      case 'email_in_use':
        return 'الإيميل ده مربوط بحساب تاني.';
      case 'bad_google_token':
        return 'جوجل ما أكدش الحساب. جرّب تاني.';
      case 'logs_limit':
        return 'بعت سجلات كتير النهارده. جرّب بكرة.';
      case 'too_many_correct':
        return 'تقدر تختار ${extra['max'] ?? 5} أسامي صح بس للرقم ده. شيل علامة ✓ من اسم تاني الأول.';
      case 'bad_family_code':
        return 'كود العيلة غلط.';
      case 'family_inactive':
        return 'اشتراك العيلة ده مش شغال دلوقتي.';
      case 'already_in_family':
        return 'إنت في عيلة بالفعل. اخرج منها الأول.';
      case 'family_full':
        return 'العيلة دي مكتملة.';
      case 'no_verified_phone':
        return 'لازم تأكد رقم موبايلك الأول.';
      case 'invalid_number':
        return 'الرقم مش صحيح.';
      case 'own_number':
        return 'ده رقمك أنت.';
      case 'bad_referral_code':
        return 'كود الدعوة مش صحيح. راجعه أو سيب الخانة فاضية.';
      case 'too_many_names':
        return 'وصلت للحد الأقصى من الأسماء اللي تقدر تضيفها للرقم ده. تقدر تصوّت على الأسماء الموجودة.';
      case 'not_found':
        return 'الاسم ده مبقاش موجود. افتح الرقم تاني.';
      case 'not_signed_in':
        return 'لازم تسجل دخول تاني.';
      case 'no_account':
        return 'مفيش حساب بالرقم ده. ارجع واختار "تسجيل جديد".';
      case 'phone_in_use':
        return 'الرقم ده عليه حساب تاني بالفعل.';
      case 'otp_daily_limit':
        return 'وصلت للحد المسموح من محاولات التأكيد النهارده. جرّب بكرة.';
      case 'network':
        return 'مفيش اتصال بالإنترنت.';
      default:
        return 'حصل خطأ، جرّب تاني.';
    }
  }

  @override
  String toString() => 'ApiError($code)';
}

/// Values from the server shown in several screens.
class AppInfo {
  static int pointsPerConfirm = 2;

  /// How long things are kept on the phone (hours), set on the server (note 57).
  static int meRefreshHours = 6;

  static void update(Map<String, dynamic> me) {
    pointsPerConfirm = (me['points_per_confirm'] as num?)?.toInt() ?? pointsPerConfirm;
    final timing = me['timing'];
    if (timing is Map) {
      meRefreshHours = (timing['me_refresh_hours'] as num?)?.toInt() ?? meRefreshHours;
      // The Android caller ID service reads these as text "cfg_<name>".
      for (final e in timing.entries) {
        if (e.value is num) NativeCallerId.setText('cfg_${e.key}', '${e.value}');
      }
    }
  }
}

/// All calls go through the 'api' Edge Function; the app never reads tables.
class Api {
  static const _ownPoints = {'me', 'ad_reward', 'buy_search', 'who_searched'};
  static Future<Map<String, dynamic>> _call(Map<String, dynamic> body,
      {Map<String, String>? headers}) async {
    try {
      final res = await Supabase.instance.client.functions
          .invoke('api', body: body, headers: headers);
      final data = res.data;
      if (body['action'] != 'send_log' && body['action'] != 'report_error') {
        Log.add('api ${body['action']} ok');
      }
      if (data is Map<String, dynamic>) {
        if (data['error'] is String) throw ApiError(data['error'] as String, data);
        // Replies carry my points balance, so it stays fresh without asking "me" (note 57).
        // The actions that change points record the change themselves.
        if (data['points'] is num && !_ownPoints.contains(body['action'])) {
          await PointsHistory.balance(data['points']);
        }
        return data;
      }
      throw ApiError('server_error');
    } on FunctionException catch (e) {
      final details = e.details;
      Log.add('api ${body['action']} -> ${e.status} ${details is Map ? details['error'] : ''}');
      if (details is Map && details['error'] is String) {
        throw ApiError(details['error'] as String, Map<String, dynamic>.from(details));
      }
      // status 0 = the request never got an answer (no network, or the app was in the background).
      throw ApiError(e.status == 401 ? 'not_signed_in' : e.status == 0 ? 'network' : 'server_error');
    } on ApiError {
      rethrow;
    } catch (e) {
      Log.add('api ${body['action']} -> network ${e.runtimeType}');
      throw ApiError('network');
    }
  }

  // WhatsApp sign-in: works before there is an account.
  static Future<Map<String, dynamic>> waStart(String e164, String mode, String nonce) => _call(
      {'action': 'wa_start', 'number': e164, 'mode': mode, 'nonce': nonce},
      headers: {'x-wa-auth': '1'});
  static Future<Map<String, dynamic>> waTake(String id, String nonce, String e164) => _call(
      {'action': 'wa_take', 'id': id, 'nonce': nonce, 'number': e164},
      headers: {'x-wa-auth': '1'});

  static Future<Map<String, dynamic>> appInfo() => _call({'action': 'app_info'}, headers: {'x-wa-auth': '1'});

  /// Full emulator test only: fake numbers +2019000000xx (allowed for the test account only).
  static Future<Map<String, dynamic>> testTools(String action) async {
    final res = await Supabase.instance.client.functions.invoke('test-tools', body: {'action': action});
    return Map<String, dynamic>.from(res.data as Map);
  }

  /// My account. Kept on the phone for AppInfo.meRefreshHours (a server setting) and
  /// until the day changes; [force] asks the server (after an action, or pull to refresh).
  static Future<Map<String, dynamic>> me({bool force = false}) async {
    final uid = Supabase.instance.client.auth.currentUser?.id ?? '';
    final now = DateTime.now();
    final today = '${now.year}-${now.month}-${now.day}';
    if (!force) {
      try {
        final raw = await NativeCallerId.getText('me_cache');
        if (raw != null && raw.isNotEmpty) {
          final c = jsonDecode(raw) as Map<String, dynamic>;
          final age = now.millisecondsSinceEpoch - ((c['t'] as num?)?.toInt() ?? 0);
          final hours = (c['h'] as num?)?.toInt() ?? AppInfo.meRefreshHours;
          // My photo comes as a link that works for an hour: with a photo, ask again after that.
          final photo = (c['data'] as Map?)?['photo_url'] != null;
          final maxAge = photo ? 55 * 60 * 1000 : hours * 3600 * 1000;
          if (c['uid'] == uid && c['day'] == today && age >= 0 && age < maxAge) {
            final me = Map<String, dynamic>.from(c['data'] as Map);
            // The balance may have changed since (ads, searches, rewards in other replies).
            final pts = await PointsHistory.saved();
            if (pts != null) me['points'] = pts;
            PointsHistory.current.value = (me['points'] as num?)?.toInt();
            Log.add('api me (phone)');
            return me;
          }
        }
      } catch (_) {}
    }
    final r = await _call({'action': 'me'});
    await PointsHistory.balance(r['points']);
    AppInfo.update(r);
    try {
      await NativeCallerId.setText('me_cache', jsonEncode({
        'uid': uid,
        'day': today,
        't': now.millisecondsSinceEpoch,
        'h': AppInfo.meRefreshHours,
        'data': r,
      }));
    } catch (_) {}
    return r;
  }

  /// The phone's file of spam numbers and business names; [since] gives only the changes.
  static Future<Map<String, dynamic>> offlineList({String? since}) =>
      _call({'action': 'offline_list', if (since != null) 'since': since});

  /// [refCode] is the friend's invite code, only used on first sign-up.
  static Future<Map<String, dynamic>> setProfile(String name, {String? refCode}) =>
      _call({
        'action': 'set_profile',
        'name': name,
        if (refCode != null && refCode.trim().isNotEmpty) 'ref_code': refCode.trim(),
      });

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

  /// vote: correct | wrong | none (clears my vote)
  static Future<Map<String, dynamic>> voteName(int nameId, String vote) =>
      _call({'action': 'vote_name', 'name_id': nameId, 'vote': vote});

  /// Spends points for one more search today.
  static Future<Map<String, dynamic>> buySearch() async {
    final r = await _call({'action': 'buy_search'});
    await PointsHistory.change(-((r['spent'] as num?)?.toInt() ?? 0), 'extra_search', r['points']);
    return r;
  }

  /// Who looked up my number (free for Pro, otherwise costs points).
  static Future<Map<String, dynamic>> whoSearched() async {
    final r = await _call({'action': 'who_searched'});
    await PointsHistory.change(-((r['spent'] as num?)?.toInt() ?? 0), 'who_searched', r['points']);
    return r;
  }

  static Future<Map<String, dynamic>> setPrivateSearch(bool on) =>
      _call({'action': 'set_private_search', 'on': on});

  static Future<Map<String, dynamic>> block(String e164, String reason) =>
      _call({'action': 'block', 'number': e164, 'reason': reason});

  static Future<Map<String, dynamic>> unblock(String e164) =>
      _call({'action': 'unblock', 'number': e164});

  static Future<Map<String, dynamic>> blocks() => _call({'action': 'blocks'});

  /// [base64Image]: a JPG/PNG/WEBP up to 512 KB.
  static Future<Map<String, dynamic>> setPhoto(String base64Image) =>
      _call({'action': 'set_photo', 'image': base64Image});

  static Future<Map<String, dynamic>> removePhoto() => _call({'action': 'remove_photo'});

  static Future<Map<String, dynamic>> reportPhoto(String e164) =>
      _call({'action': 'report_photo', 'number': e164});

  /// Enter a friend's invite code after signing up (allowed for a few days).
  static Future<Map<String, dynamic>> applyReferral(String code) =>
      _call({'action': 'apply_referral', 'code': code});

  /// Points for a rewarded ad watched to the end (daily limit on the server).
  static Future<Map<String, dynamic>> adReward() async {
    final r = await _call({'action': 'ad_reward'});
    await PointsHistory.change((r['earned'] as num?)?.toInt() ?? 0, 'ad', r['points']);
    return r;
  }

  /// A token for this phone's caller ID service (works without the login session).
  static Future<Map<String, dynamic>> deviceToken() => _call({'action': 'device_token'});

  static Future<Map<String, dynamic>> revokeDevice(String token) => _call(
        {'action': 'revoke_device', 'device_token': token},
        headers: {'x-device-token-call': '1'},
      );

  /// A sign-up stopped before a phone was linked: delete that empty account.
  static Future<Map<String, dynamic>> discardEmpty() => _call({'action': 'discard_empty'});


  static Future<Map<String, dynamic>> sendLog(
          {required String text, required String note, required Map<String, dynamic> device}) =>
      _call({'action': 'send_log', 'text': text, 'note': note, 'device': device});

  static Future<Map<String, dynamic>> reportError(
          {required String message, required String stack, required Map<String, dynamic> device}) =>
      _call({'action': 'report_error', 'message': message, 'stack': stack, 'device': device});

  /// Shows a number without using a search (opened from the caller card).
  static Future<Map<String, dynamic>> view(String e164) => _call({'action': 'view', 'number': e164});

  static Future<Map<String, dynamic>> familyStatus() => _call({'action': 'family_status'});
  static Future<Map<String, dynamic>> familyJoin(String code) =>
      _call({'action': 'family_join', 'code': code});
  static Future<Map<String, dynamic>> familyLeave() => _call({'action': 'family_leave'});
  static Future<Map<String, dynamic>> familyRemove(String memberId) =>
      _call({'action': 'family_remove', 'member_id': memberId});

  /// Marks [nameId] as the most accurate name for the number.
  static Future<Map<String, dynamic>> chooseBest(String e164, int nameId) =>
      _call({'action': 'choose_best', 'number': e164, 'name_id': nameId});
}
