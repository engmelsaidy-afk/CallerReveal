import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'api.dart';
import 'config.dart';

/// Talks to the Android side: caller ID permission, notifications,
/// and the data the call screening service needs while the app is closed.
class NativeCallerId {
  static const _ch = MethodChannel('callerreveal/native');

  static bool get available => Platform.isAndroid;

  /// {supported, role, notifications, configured}
  static Future<Map<String, dynamic>> status() async {
    if (!available) return const {'supported': false};
    try {
      final r = await _ch.invokeMapMethod<String, dynamic>('status');
      return r ?? const {'supported': false};
    } catch (_) {
      return const {'supported': false};
    }
  }

  /// Opens Android's "set as caller ID & spam app" prompt.
  static Future<bool> requestRole() async {
    if (!available) return false;
    final ok = await _ch.invokeMethod<bool>('requestRole');
    await _ch.invokeMethod('requestNotifications');
    return ok ?? false;
  }

  /// Opens Android's "Display over other apps" page for the colored caller card.
  static Future<void> requestOverlay() async {
    if (!available) return;
    try {
      await _ch.invokeMethod('requestOverlay');
    } catch (_) {}
  }

  static Future<T?> _call<T>(String method, [Map<String, dynamic>? args]) async {
    if (!available) return null;
    try {
      return await _ch.invokeMethod<T>(method, args);
    } catch (_) {
      return null;
    }
  }

  static Future<bool> blockHidden() async {
    final m = await _call<Map>('settings');
    return m?['blockHidden'] == true;
  }

  static Future<void> setBlockHidden(bool on) => _call('setBlockHidden', {'on': on});

  /// Shows a sample colored card. kind: SPAM, SUSPICIOUS, CONFIRMED, UNCONFIRMED.
  static Future<bool> testOverlay(String kind, String title, String line1,
      {String? line2, String? hint}) async {
    return await _call<bool>('testOverlay',
            {'kind': kind, 'title': title, 'line1': line1, 'line2': line2, 'hint': hint}) ??
        false;
  }

  /// Other caller ID apps on this phone (Truecaller, Getcontact) whose popup may cover ours.
  static Future<List<Map<String, String>>> otherCallerApps() async {
    final l = await _call<List>('otherCallerApps') ?? const [];
    return l.map((e) => Map<String, String>.from(e as Map)).toList();
  }

  static Future<void> openAppSettings(String package) => _call('openAppSettings', {'package': package});

  static Future<void> openDefaultApps() => _call('openDefaultApps');

  /// Number from the "who called you? add the name" notification, if the app was opened from it.
  static Future<String?> takePendingNumber() => _call<String>('takePendingNumber');

  /// 'add_name' when the app was opened from "who called you? add the name".
  static Future<String?> takePendingAction() => _call<String>('takePendingAction');

  /// Lets the app know when a call ends (for "who was it? add the name").
  static Future<void> requestPhoneState() => _call('requestPhoneState');

  static Future<void> setOnboarded() => _call('setOnboarded');

  /// Name from the mobile network to put in the add-name box (rare), if any.
  static Future<String?> takePendingName() => _call<String>('takePendingName');

  /// Calls CallerReveal checked, newest first: {number, kind, name, time}.
  static Future<List<Map<String, dynamic>>> callHistory() async {
    final raw = await _call<String>('callHistory');
    if (raw == null) return const [];
    try {
      return (jsonDecode(raw) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<void> clearHistory() => _call('clearHistory');

  /// Package of the phone (dialer) app.
  static Future<String?> defaultDialer() => _call<String>('defaultDialer');

  /// Android's "Display over other apps" page.
  static Future<void> openOverlayList(String package) => _call('openOverlayList', {'package': package});

  static Future<bool> getFlag(String key) async => await _call<bool>('getFlag', {'key': key}) ?? false;
  static Future<void> setFlag(String key, bool on) => _call('setFlag', {'key': key, 'on': on});

  /// Opens WhatsApp's share screen with the invite image and text.
  static Future<bool> shareWhatsApp(String text, Uint8List? image) async =>
      await _call<bool>('shareWhatsApp', {'text': text, 'image': image}) ?? false;

  /// Makes sure this phone has its own token and the latest block list.
  /// Safe to call often; errors are ignored (the app keeps working without it).
  static Future<void> sync() async {
    if (!available) return;
    try {
      final existing = await _ch.invokeMethod<String>('deviceToken');
      if (existing == null) {
        final res = await Api.deviceToken();
        await _ch.invokeMethod('saveConfig', {
          'url': supabaseUrl,
          'key': supabaseKey,
          'deviceToken': res['device_token'],
        });
      }
      await syncNow();
      await syncBlocked();
      await syncOffline();
    } catch (_) {}
  }

  static Future<String?> getText(String key) => _call<String>('getText', {'key': key});
  static Future<void> setText(String key, String value) => _call('setText', {'key': key, 'value': value});

  /// Battery "Unrestricted": opens CallerReveal's page in Android settings.
  static Future<void> openBattery() => _call('openBattery');

  /// The file of spam numbers and business names (note 58): the whole file every
  /// few days (the server decides), only the changes in between.
  static Future<void> syncOffline() async {
    if (!available) return;
    try {
      final info = await _ch.invokeMapMethod<String, dynamic>('offlineInfo') ?? const {};
      final updated = (info['updated'] as num?)?.toInt() ?? 0;
      final hours = (await getText('offline_hours')) ?? '24';
      final age = DateTime.now().millisecondsSinceEpoch - updated;
      if (updated > 0 && age < (int.tryParse(hours) ?? 24) * 3600 * 1000) return;
      final since = await getText('offline_since');
      final res = await Api.offlineList(since: (since == null || since.isEmpty || updated == 0) ? null : since);
      await setText('offline_hours', '${res['refresh_hours'] ?? 24}');
      if (res['full'] == false) {
        await _ch.invokeMethod('mergeOffline', {
          'items': jsonEncode(res['items'] ?? const []),
          'removed': jsonEncode(res['removed'] ?? const []),
        });
      } else {
        await _ch.invokeMethod('saveOffline', {'items': jsonEncode(res['items'] ?? const [])});
      }
      if (res['now'] is String) await setText('offline_since', res['now'] as String);
    } catch (_) {}
  }

  /// The phone keeps the last callers for a while; after I change something about
  /// a number (name, vote, report, block) its next call asks the server again.
  static Future<void> forgetCaller(String number) async {
    if (!available) return;
    try {
      await _ch.invokeMethod('forgetCaller', {'number': number});
    } catch (_) {}
  }

  /// Sends the calls and 👍 / 👎 the phone collected (when the app opens).
  static Future<void> syncNow() async {
    if (!available) return;
    try {
      await _ch.invokeMethod('syncNow', {'force': true});
    } catch (_) {}
  }

  static Future<void> syncBlocked() async {
    if (!available) return;
    try {
      final res = await Api.blocks();
      final numbers = ((res['blocks'] as List?) ?? const [])
          .map((b) => (b as Map)['number'] as String?)
          .whereType<String>()
          .toList();
      await _ch.invokeMethod('saveBlocked', {'numbers': numbers});
    } catch (_) {}
  }

  /// On sign-out: forget the token on the server and on the phone.
  static Future<void> clear() async {
    if (!available) return;
    try {
      final token = await _ch.invokeMethod<String>('deviceToken');
      if (token != null) await Api.revokeDevice(token);
      await _ch.invokeMethod('clear');
    } catch (_) {}
  }
}
