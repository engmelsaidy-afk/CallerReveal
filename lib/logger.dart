import 'dart:io' show Platform;

import 'package:flutter/services.dart';

import 'api.dart';
import 'config.dart';

/// Diagnostic log: the last few hundred events on this phone (app + caller ID service),
/// shared with the Android side so calls are logged even while the app is closed.
/// Phone numbers are masked (only the last 3 digits are kept).
class Log {
  static const _ch = MethodChannel('callerreveal/native');
  static final List<String> _memory = []; // used where there is no Android side

  static String mask(String text) => text.replaceAllMapped(
        RegExp(r'\+?\d[\d ]{6,}\d'),
        (m) {
          final digits = m.group(0)!.replaceAll(RegExp(r'\D'), '');
          return '•••${digits.substring(digits.length - 3)}';
        },
      );

  static String _stamp() {
    final t = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(t.day)}/${two(t.month)} ${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
  }

  static void add(String message) {
    final line = '${_stamp()}  ${mask(message)}';
    if (Platform.isAndroid) {
      _ch.invokeMethod('log', {'line': line}).catchError((_) => null);
    } else {
      _memory.add(line);
      if (_memory.length > 300) _memory.removeAt(0);
    }
  }

  static Future<String> read() async {
    if (!Platform.isAndroid) return _memory.join('\n');
    try {
      return await _ch.invokeMethod<String>('readLog') ?? '';
    } catch (_) {
      return '';
    }
  }

  static Future<Map<String, dynamic>> device() async {
    final base = <String, dynamic>{'app': appVersionLabel, 'platform': Platform.operatingSystem};
    if (!Platform.isAndroid) return base;
    try {
      final d = await _ch.invokeMapMethod<String, dynamic>('deviceInfo');
      return {...base, ...?d};
    } catch (_) {
      return base;
    }
  }

  /// Sends the whole log to the server (the user pressed "send").
  static Future<void> send(String note) async {
    final text = await read();
    await Api.sendLog(text: text, note: mask(note), device: await device());
  }

  /// Unexpected error: logged here and reported to the server automatically.
  static Future<void> error(Object e, StackTrace? stack) async {
    final msg = mask(e.toString());
    add('ERROR $msg');
    try {
      final trace = stack?.toString().split('\n').take(12).join('\n') ?? '';
      await Api.reportError(message: msg, stack: mask(trace), device: await device());
    } catch (_) {
      // Offline or over the daily limit: it stays in the local log.
    }
  }
}
