/// Turns what the user typed into E.164 (+201001234567). Egypt is the default
/// country. Mirrors toE164() in supabase/functions/api/index.ts.
String? toE164(String raw) {
  // Arabic-Indic digits to Latin
  final latin = raw.replaceAllMapped(
    RegExp('[٠-٩]'),
    (m) => String.fromCharCode(m[0]!.codeUnitAt(0) - 0x0660 + 0x30),
  );
  final hadPlus = latin.trim().startsWith('+');
  var digits = latin.replaceAll(RegExp(r'\D'), '');
  if (digits.isEmpty) return null;

  if (hadPlus) {
    // already international
  } else if (digits.startsWith('00')) {
    digits = digits.substring(2);
  } else if (digits.startsWith('0')) {
    digits = '20${digits.substring(1)}'; // local Egyptian number
  } else if (digits.startsWith('20') && digits.length >= 11) {
    // Egyptian number written without + or 0
  } else if (digits.startsWith('1') && digits.length == 10) {
    digits = '20$digits'; // mobile written without the leading 0
  } else {
    return null;
  }

  if (digits.length < 8 || digits.length > 15) return null;
  if (digits.startsWith('201') && digits.length != 12) return null;
  return '+$digits';
}

/// Keeps left-to-right text (a phone number, a code) in order when it sits
/// inside an Arabic sentence. Without this, "0122 252 8951" shows as
/// "8951 252 0122".
String ltr(String text) => '⁦$text⁩';

/// +201001234567 -> 0100 123 4567 for display.
String displayNumber(String e164) {
  if (e164.startsWith('+20') && e164.length == 13) {
    final local = '0${e164.substring(3)}';
    return '${local.substring(0, 4)} ${local.substring(4, 7)} ${local.substring(7)}';
  }
  return e164;
}
