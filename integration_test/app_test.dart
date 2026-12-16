// Full test on an emulator (only when asked): signs in with the test account, goes
// through the app like a user and takes a screenshot of each screen, in light and dark.
// Run by .github/scripts/full_test.sh with flutter drive.
//
// Fake numbers (019 is not a real prefix), set up by the test-tools function:
//   01900000001 spam, 01900000002 suspicious, 01900000003 business (confirmed),
//   01900000004 unconfirmed name, 01900000005 unknown, 01900000006 blocked at the end.

import 'package:callerid/api.dart';
import 'package:callerid/brand.dart';
import 'package:callerid/main.dart' as app;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

const testPhone = String.fromEnvironment('TEST_PHONE', defaultValue: '01000000099');
const testCode = String.fromEnvironment('TEST_CODE', defaultValue: '100099');

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  var surface = false;

  testWidgets('full app walk-through', (t) async {
    // Waits up to [seconds] for [f] to show (no pumpAndSettle: spinners never settle).
    Future<bool> wait(Finder f, {int seconds = 30, bool must = true}) async {
      final end = DateTime.now().add(Duration(seconds: seconds));
      while (DateTime.now().isBefore(end)) {
        await t.pump(const Duration(milliseconds: 300));
        if (f.evaluate().isNotEmpty) return true;
      }
      if (must) throw TestFailure('Not found in ${seconds}s: $f');
      return false;
    }

    Future<void> settle([int ms = 1500]) async {
      for (var i = 0; i < ms ~/ 250; i++) {
        await t.pump(const Duration(milliseconds: 250));
      }
    }

    Future<void> shot(String name) async {
      if (!surface) {
        await binding.convertFlutterSurfaceToImage();
        surface = true;
      }
      await settle();
      await binding.takeScreenshot(name);
      debugPrint('SHOT $name');
    }

    Future<void> tap(Finder f) async {
      await wait(f);
      await t.ensureVisible(f.first);
      await t.tap(f.first);
      await settle(800);
    }

    Future<void> back() async {
      await t.pageBack();
      await settle();
    }

    await AppTheme.choose('light');
    app.startApp(catchErrors: false);
    await wait(find.text('تسجيل جديد'), seconds: 60);
    await shot('01_welcome_light');

    // Sign in: new account path (signs in if the account exists), test SMS code.
    await tap(find.text('تسجيل جديد'));
    await shot('02_auth_choice');
    await tap(find.text('واتساب (كود على رقمك)'));
    await shot('03_whatsapp');
    await tap(find.text('كود SMS (أرقام التجربة بس)'));
    await t.enterText(find.byType(TextField).first, testPhone);
    await tap(find.text('ابعت الكود'));
    await wait(find.text('الكود'));
    await t.enterText(find.byType(TextField).first, testCode);
    await settle(3000);

    // First time: name, permissions, invite.
    final name = find.text('اسمك إيه؟');
    final perms = find.text('جهّز تمييز المتصل');
    final home = find.text('ابحث عن أي رقم');
    final firstTime = find.byWidgetPredicate(
        (w) => w is Text && {'اسمك إيه؟', 'جهّز تمييز المتصل', 'بعدين'}.contains(w.data));
    for (var i = 0; i < 6; i++) {
      await wait(find.byWidgetPredicate((w) =>
          w is Text && {'اسمك إيه؟', 'جهّز تمييز المتصل', 'ابحث عن أي رقم', 'بعدين'}.contains(w.data)), seconds: 60);
      // The home screen opens the permissions screen (and after a new sign-up, the
      // invite screen) a moment later: give them time to come up.
      if (home.evaluate().isNotEmpty && !await wait(firstTime, seconds: 8, must: false)) break;
      if (name.evaluate().isNotEmpty) {
        await shot('04_name');
        await t.enterText(find.byType(TextField).first, 'اختبار آلي');
        await tap(find.text('حفظ'));
      } else if (perms.evaluate().isNotEmpty) {
        await shot('05_permissions');
        await tap(find.textContaining('كمّل وبعدين').evaluate().isNotEmpty
            ? find.textContaining('كمّل وبعدين')
            : find.text('يلا نبدأ'));
      } else if (find.text('بعدين').evaluate().isNotEmpty && home.evaluate().isEmpty) {
        await shot('06_invite_first');
        await tap(find.text('بعدين'));
      } else {
        break;
      }
    }
    await wait(home, seconds: 60);

    // Test data: undo the last run, then set up the fake numbers.
    debugPrint('cleanup ${await Api.testTools('cleanup')}');
    debugPrint('fixture ${await Api.testTools('fixture')}');

    Future<void> tabs(String look) async {
      await shot('10_home_$look');
      await tap(find.text('المكالمات'));
      await shot('11_calls_$look');
      await tap(find.text('المحظورين'));
      await shot('12_blocked_$look');
      await tap(find.text('Pro'));
      await shot('13_pro_$look');
      await t.drag(find.byType(PageView), const Offset(300, 0));
      await shot('14_pro_family_$look');
      await tap(find.text('حسابي'));
      await shot('15_account_$look');
      await t.drag(find.byType(Scrollable).first, const Offset(0, -900));
      await shot('16_account_bottom_$look');
      await tap(find.text('الرئيسية'));
    }

    Future<void> search(String number) async {
      await t.enterText(find.widgetWithText(TextField, 'ابحث عن أي رقم'), number);
      await tap(find.byIcon(Icons.search));
      await wait(find.byWidgetPredicate((w) =>
          w is Text &&
          {'متوسط المكالمات', 'مفيش بيانات للرقم ده', 'صاحب الرقم طلب إخفاء بياناته.'}.contains(w.data)));
    }

    await tabs('light');

    // Number pages.
    await search('01900000001');
    await shot('20_number_spam');
    await back();
    await search('01900000002');
    await shot('21_number_suspicious');
    await back();
    await search('01900000003');
    await shot('22_number_business');
    await back();
    await search('01900000004');
    await shot('23_number_unconfirmed');
    await tap(find.text('✓ صح'));
    await shot('24_voted_correct');
    await tap(find.text('أضف اسم تاني للرقم'));
    await t.enterText(find.byType(TextField).last, 'اسم من الاختبار');
    await tap(find.text('إضافة'));
    await shot('25_name_added');
    await back();
    await search('01900000005');
    await shot('26_number_unknown');
    await tap(find.textContaining('بلّغ إنه سبام'));
    await shot('27_report_reasons');
    await tap(find.text('مبيعات وتسويق'));
    await shot('28_reported');
    await tap(find.text('احظر الرقم'));
    await tap(find.descendant(of: find.byType(BottomSheet), matching: find.byIcon(Icons.block)));
    await shot('29_blocked');
    await tap(find.text('فك الحظر'));
    await back();

    // Dark look.
    await tap(find.text('حسابي'));
    await tap(find.text('الشكل'));
    await shot('30_theme_sheet');
    await tap(find.text('داكن'));
    await tap(find.text('الرئيسية'));
    await tabs('dark');
    await search('01900000001');
    await shot('31_number_spam_dark');
    await back();
    await search('01900000004');
    await shot('32_number_unconfirmed_dark');
    await back();

    // Big text (130%, as many people set it): look for cut or overflowing text.
    binding.platformDispatcher.textScaleFactorTestValue = 1.3;
    await settle();
    await shot('35_home_bigtext');
    await search('01900000004');
    await shot('36_number_bigtext');
    await back();
    await tap(find.text('حسابي'));
    await shot('37_account_bigtext');
    await tap(find.text('الرئيسية'));
    binding.platformDispatcher.clearTextScaleFactorTestValue();
    await settle();

    // Leave one fake number blocked, for the call test that runs next.
    await search('01900000006');
    await tap(find.text('احظر الرقم'));
    await tap(find.descendant(of: find.byType(BottomSheet), matching: find.byIcon(Icons.block)));
    await back();
    await settle(3000);
    debugPrint('WALKTHROUGH DONE');
  }, timeout: const Timeout(Duration(minutes: 15)));
}
