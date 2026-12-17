import 'dart:convert';

import 'native.dart';

/// My votes, kept on this phone: the server deletes votes once a name is confirmed
/// (or after 30 days), so the app remembers what I chose. Shared with the 👍 / 👎 card
/// after calls (Android writes the same "votes" text).
class VoteStore {
  static const _key = 'votes';
  static const _max = 500;

  static Future<Map<String, int>> read() async {
    try {
      final raw = await NativeCallerId.getText(_key);
      if (raw == null || raw.isEmpty) return {};
      return (jsonDecode(raw) as Map).map((k, v) => MapEntry('$k', (v as num).toInt()));
    } catch (_) {
      return {};
    }
  }

  /// vote: 1, -1, or 0 to forget it.
  static Future<void> save(int nameId, int vote) async {
    final map = await read();
    map.remove('$nameId');
    if (vote != 0) map['$nameId'] = vote;
    while (map.length > _max) {
      map.remove(map.keys.first);
    }
    await NativeCallerId.setText(_key, jsonEncode(map));
  }
}
