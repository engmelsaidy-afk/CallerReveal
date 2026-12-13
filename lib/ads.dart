import 'dart:async';
import 'dart:io' show Platform;

import 'package:google_mobile_ads/google_mobile_ads.dart';

/// Rewarded ads ("watch an ad, get a point").
/// Uses Google's TEST ad unit until the app is on Google Play and has its own AdMob ids.
class Ads {
  static const _rewardedTestUnit = 'ca-app-pub-3940256099942544/5224354917';
  static const rewardedUnit = String.fromEnvironment('ADMOB_REWARDED', defaultValue: _rewardedTestUnit);

  static bool _started = false;

  static Future<void> init() async {
    if (_started || !Platform.isAndroid) return;
    _started = true;
    await MobileAds.instance.initialize();
  }

  /// Loads and shows one rewarded ad.
  /// Returns true only if the user watched it to the end.
  static Future<bool> showRewarded() async {
    await init();
    final loaded = Completer<RewardedAd?>();
    await RewardedAd.load(
      adUnitId: rewardedUnit,
      request: const AdRequest(),
      rewardedAdLoadCallback: RewardedAdLoadCallback(
        onAdLoaded: (ad) => loaded.complete(ad),
        onAdFailedToLoad: (_) => loaded.complete(null),
      ),
    );
    final ad = await loaded.future.timeout(const Duration(seconds: 20), onTimeout: () => null);
    if (ad == null) throw StateError('no_ad');

    final closed = Completer<void>();
    var earned = false;
    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (ad) {
        ad.dispose();
        if (!closed.isCompleted) closed.complete();
      },
      onAdFailedToShowFullScreenContent: (ad, _) {
        ad.dispose();
        if (!closed.isCompleted) closed.complete();
      },
    );
    await ad.show(onUserEarnedReward: (_, __) => earned = true);
    await closed.future;
    return earned;
  }
}
