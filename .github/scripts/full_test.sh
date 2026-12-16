#!/usr/bin/env bash
# Full test on the emulator (only when asked): the app walk-through with screenshots,
# then caller ID with fake calls, with and without internet. Results go to shots/.
set -u
PKG=com.callerreveal.app
mkdir -p shots
FAIL=0

adb shell settings put global window_animation_scale 0
adb shell settings put global transition_animation_scale 0
adb shell settings put global animator_duration_scale 0

echo "===== 1. App walk-through ====="
flutter drive --driver=test_driver/integration_test.dart --target=integration_test/app_test.dart \
  -d emulator-5554 --dart-define=APP_TEST=true --dart-define=APP_VERSION="$(tr -d ' \n' < VERSION)" \
  --dart-define=APP_BUILD=full-test 2>&1 | tee drive.log
if grep -q "Some tests failed" drive.log || ! grep -q "WALKTHROUGH DONE" drive.log; then echo "WALK-THROUGH FAILED"; FAIL=1; fi
cp screenshots/*.png shots/ 2>/dev/null || true

echo "===== 2. Caller ID with fake calls ====="
adb shell cmd role add-role-holder --user 0 android.app.role.CALL_SCREENING $PKG
adb shell pm grant $PKG android.permission.READ_PHONE_STATE || true
adb shell pm grant $PKG android.permission.POST_NOTIFICATIONS || true
adb shell appops set $PKG SYSTEM_ALERT_WINDOW allow
adb shell dumpsys deviceidle whitelist +$PKG
adb shell input keyevent KEYCODE_HOME
sleep 3

call() {
  local number=$1 tag=$2
  adb logcat -c
  adb emu gsm call "$number"
  sleep 9
  adb exec-out screencap -p > "shots/40_call_${tag}.png"
  adb emu gsm cancel "$number"
  sleep 5
  adb exec-out screencap -p > "shots/41_after_${tag}.png"
  echo "--- $tag ($number)" >> calls.log
  adb logcat -d | grep -E "CallerRevealCID|AndroidRuntime" >> calls.log || true
  adb shell input keyevent KEYCODE_HOME
  sleep 2
}

call 01900000001 1_spam
call 01900000002 2_suspicious
call 01900000003 3_business
call 01900000004 4_unconfirmed
call 01900000005 5_unknown
call 01900000006 6_blocked

echo "===== 3. Calls with no internet ====="
adb shell svc wifi disable
adb shell svc data disable
sleep 4
call 01900000001 7_offline_spam_remembered
call 01900000008 8_offline_unknown
adb shell svc wifi enable
adb shell svc data enable

echo "===== Call log ====="
cat calls.log
adb exec-out run-as $PKG cat files/../shared_prefs/callerreveal_native.xml 2>/dev/null | grep -o 'call_history[^<]*' | head -c 3000 || true

# Each fake call must have reached the caller ID service.
for t in 1_spam 2_suspicious 3_business 4_unconfirmed 5_unknown 6_blocked; do
  awk "/--- $t/{f=1;next} /---/{f=0} f" calls.log | grep -q CallerRevealCID || { echo "NO SCREENING FOR $t"; FAIL=1; }
done
awk '/--- 6_blocked/{f=1;next} /---/{f=0} f' calls.log | grep -q "blocked" || echo "WARNING: blocked number was not rejected"

ls -la shots
exit $FAIL
