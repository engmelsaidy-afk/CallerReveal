import 'package:callerid/phone_utils.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('toE164 handles common Egyptian formats', () {
    const cases = {
      '01001234567': '+201001234567',
      '0100 123 4567': '+201001234567',
      '+20 100 123 4567': '+201001234567',
      '00201001234567': '+201001234567',
      '201001234567': '+201001234567',
      '1001234567': '+201001234567',
      '٠١٠٠١٢٣٤٥٦٧': '+201001234567',
      '0223456789': '+20223456789',
      '+966501234567': '+966501234567',
    };
    cases.forEach((input, want) => expect(toE164(input), want, reason: input));
  });

  test('toE164 rejects bad numbers', () {
    for (final input in ['010012345', 'abc', '', '12345']) {
      expect(toE164(input), isNull, reason: input);
    }
  });

  test('ltr wraps text in directional isolates', () {
    expect(ltr('0100 123 4567'), '⁦0100 123 4567⁩');
  });

  test('displayNumber formats Egyptian mobiles', () {
    expect(displayNumber('+201001234567'), '0100 123 4567');
    expect(displayNumber('+966501234567'), '+966501234567');
  });
}
