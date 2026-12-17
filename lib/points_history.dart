import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'native.dart';

/// The points history lives on this phone only (the server keeps just the balance).
/// Changes the app makes itself are saved with their reason; anything else
/// (a friend joined, a name you helped confirm) shows up as a change in the balance.
class PointsHistory {
  static const _listKey = 'points_history';
  static const _lastKey = 'points_last';
  static const _max = 200;

  /// The last balance the server gave (any reply). Screens listen to it, so the
  /// balance is right everywhere even when the account itself is kept on the phone.
  static final ValueNotifier<int?> current = ValueNotifier<int?>(null);

  /// The last balance saved on this phone (when the account comes from the phone's copy).
  static Future<int?> saved() async => int.tryParse((await NativeCallerId.getText(_lastKey)) ?? '');

  /// A change the app knows the reason for. [balance] is the server's new balance.
  static Future<void> change(int delta, String reason, Object? balance) async {
    if (delta != 0) await _add(delta, reason);
    final b = _toInt(balance);
    if (b != null) {
      current.value = b;
      await NativeCallerId.setText(_lastKey, '$b');
    }
  }

  /// The balance from the server (on every "me"): a difference we didn't cause is a reward.
  static Future<void> balance(Object? points) async {
    final b = _toInt(points);
    if (b == null) return;
    final last = int.tryParse((await NativeCallerId.getText(_lastKey)) ?? '');
    if (last != null && last != b) await _add(b - last, b > last ? 'reward' : 'spent');
    current.value = b;
    await NativeCallerId.setText(_lastKey, '$b');
  }

  static Future<List<Map<String, dynamic>>> read() async {
    try {
      final raw = await NativeCallerId.getText(_listKey);
      if (raw == null || raw.isEmpty) return [];
      return (jsonDecode(raw) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> _add(int delta, String reason) async {
    final list = await read();
    list.insert(0, {'at': DateTime.now().toIso8601String(), 'delta': delta, 'reason': reason});
    if (list.length > _max) list.removeRange(_max, list.length);
    await NativeCallerId.setText(_listKey, jsonEncode(list));
  }

  static int? _toInt(Object? v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}');

  static String label(String reason) => switch (reason) {
        'ad' => 'إعلان اتفرجت عليه',
        'extra_search' => 'بحث إضافي',
        'who_searched' => 'مين دوّر على رقمك',
        'reward' => 'مكافأة (دعوة صديق أو اسم ساعدت في تأكيده)',
        _ => 'صرف نقاط',
      };
}
