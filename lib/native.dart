import 'dart:io' show Platform;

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
      await syncBlocked();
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
