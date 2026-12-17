import 'package:flutter/material.dart';

import '../ads.dart';
import '../api.dart';
import '../brand.dart';
import '../logger.dart';
import '../native.dart';
import '../points_history.dart';
import '../phone_utils.dart';
import 'account_screen.dart';
import 'blocks_screen.dart';
import 'caller_id_screen.dart';
import 'calls_screen.dart';
import 'invite_screen.dart';
import 'number_screen.dart';
import 'permissions_screen.dart';
import 'phone_screen.dart';
import 'pro_screen.dart';
import 'who_searched_screen.dart';

/// The app after sign-in: five tabs (home, calls, blocked numbers, Pro, my account).
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.me, required this.onChanged});

  final Map<String, dynamic> me;
  final VoidCallback onChanged;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    NativeCallerId.sync();
    _openPendingNumber();
    WidgetsBinding.instance.addPostFrameCallback((_) => _onboard());
    if (AuthNotice.fromSignup) {
      AuthNotice.fromSignup = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('الرقم ده متسجل قبل كده، فدخلناك على حسابك.'),
        ));
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _openPendingNumber();
      NativeCallerId.syncNow();
      NativeCallerId.syncOffline();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Kept until the number screen really opens: if this screen is rebuilt meanwhile,
  // the next one opens it.
  static String? _pendingNumber;
  static String? _pendingAction;
  static String? _pendingName;
  bool _opening = false;

  /// Opened from "who called you? add the name": show that number with the add-name box open.
  Future<void> _openPendingNumber() async {
    final e164 = await NativeCallerId.takePendingNumber();
    if (e164 != null) {
      _pendingNumber = e164;
      _pendingAction = await NativeCallerId.takePendingAction();
      _pendingName = await NativeCallerId.takePendingName();
    }
    final number = _pendingNumber;
    if (number == null || _opening || !mounted) return;
    _opening = true;
    Log.add('opened from add-name (${_pendingAction ?? 'view'})');
    Map<String, dynamic> result;
    try {
      result = await Api.view(number);
    } catch (_) {
      result = const {'has_data': false};
    }
    _opening = false;
    if (!mounted || _pendingNumber != number) return;
    final action = _pendingAction;
    final hint = _pendingName;
    _pendingNumber = _pendingAction = _pendingName = null;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => NumberScreen(e164: number, result: result, addName: action == 'add_name', nameHint: hint),
    ));
    _calls.currentState?.reload();
  }

  final _calls = GlobalKey<CallsScreenState>();

  // First time after sign-in: the permissions screen (once).
  // Then, after a new sign-up: "invite your friends" (once).
  Future<void> _onboard() async {
    final st = await NativeCallerId.status();
    if (!mounted) return;
    if (st['supported'] == true && st['onboarded'] != true) {
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PermissionsScreen()));
    }
    if (!mounted || !InviteScreen.offerAfterSignup || widget.me['referral'] is! Map) return;
    InviteScreen.offerAfterSignup = false;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => InviteScreen(
        referral: Map<String, dynamic>.from(widget.me['referral'] as Map),
        canEnterCode: false,
        firstTime: true,
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final b = Brand.of(context);
    final pages = [
      _HomeTab(me: widget.me, onChanged: widget.onChanged, openTab: (i) => setState(() => _tab = i)),
      CallsScreen(key: _calls),
      const BlocksScreen(),
      ProScreen(me: widget.me),
      AccountScreen(me: widget.me, onChanged: widget.onChanged),
    ];
    return Scaffold(
      body: IndexedStack(index: _tab, children: pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) {
          setState(() => _tab = i);
          if (i == 0) NativeCallerId.syncBlocked();
          if (i == 1) _calls.currentState?.reload();
        },
        destinations: [
          NavigationDestination(
              icon: const Icon(Icons.home_outlined),
              selectedIcon: Icon(Icons.home, color: b.accent),
              label: 'الرئيسية'),
          NavigationDestination(
              icon: const Icon(Icons.call_outlined),
              selectedIcon: Icon(Icons.call, color: b.accent),
              label: 'المكالمات'),
          NavigationDestination(
              icon: const Icon(Icons.block_outlined),
              selectedIcon: Icon(Icons.block, color: b.accent),
              label: 'المحظورين'),
          NavigationDestination(
              icon: const Icon(Icons.workspace_premium_outlined),
              selectedIcon: Icon(Icons.workspace_premium, color: b.accent),
              label: 'Pro'),
          NavigationDestination(
              icon: const Icon(Icons.person_outline),
              selectedIcon: Icon(Icons.person, color: b.accent),
              label: 'حسابي'),
        ],
      ),
    );
  }
}

class _HomeTab extends StatefulWidget {
  const _HomeTab({required this.me, required this.onChanged, required this.openTab});

  final Map<String, dynamic> me;
  final VoidCallback onChanged;
  final void Function(int) openTab;

  @override
  State<_HomeTab> createState() => _HomeTabState();
}

class _HomeTabState extends State<_HomeTab> with WidgetsBindingObserver {
  final _number = TextEditingController();
  late int? _left = widget.me['searches_left'] as int?;
  late int _points = PointsHistory.current.value ?? (widget.me['points'] as num?)?.toInt() ?? 0;
  bool _busy = false;
  String? _error;
  late int _adsLeft = (widget.me['ads_left'] as num?)?.toInt() ?? 0;
  late final int _adsLimit = (widget.me['ads_daily_limit'] as num?)?.toInt() ?? 20;
  bool _adBusy = false;
  Map<String, dynamic> _cid = const {};

  bool get _unlimited => widget.me['unlimited'] == true;
  bool get _isPro => widget.me['pro_plan'] != null;
  int get _searchCost => ((widget.me['costs'] as Map?)?['extra_search'] as num?)?.toInt() ?? 1;
  int get _whoCost => ((widget.me['costs'] as Map?)?['who_searched'] as num?)?.toInt() ?? 5;

  void _pointsChanged() {
    final p = PointsHistory.current.value;
    if (mounted && p != null && p != _points) setState(() => _points = p);
  }

  @override
  void initState() {
    super.initState();
    PointsHistory.current.addListener(_pointsChanged);
    WidgetsBinding.instance.addObserver(this);
    _refreshCid();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshCid();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    PointsHistory.current.removeListener(_pointsChanged);
    _number.dispose();
    super.dispose();
  }

  Future<void> _refreshCid() async {
    final st = await NativeCallerId.status();
    if (mounted) setState(() => _cid = st);
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _watchAd() async {
    setState(() => _adBusy = true);
    try {
      final earned = await Ads.showRewarded();
      if (!earned) {
        _snack('لازم تكمّل الإعلان للآخر علشان تاخد النقطة.');
        return;
      }
      final res = await Api.adReward();
      setState(() {
        _points = (res['points'] as num?)?.toInt() ?? _points;
        _adsLeft = (res['ads_left'] as num?)?.toInt() ?? (_adsLeft - 1);
      });
      _snack('مبروك! كسبت ${res['earned'] ?? 1} نقطة.');
    } on ApiError catch (e) {
      if (e.code == 'ads_limit') setState(() => _adsLeft = 0);
      _snack(e.message);
    } catch (_) {
      _snack('مفيش إعلان متاح دلوقتي، جرّب كمان شوية.');
    } finally {
      if (mounted) setState(() => _adBusy = false);
    }
  }

  Future<void> _search() async {
    final e164 = toE164(_number.text);
    if (e164 == null) {
      setState(() => _error = 'الرقم مش صحيح.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await Api.search(e164);
      if (result['searches_left'] is int) _left = result['searches_left'] as int;
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => NumberScreen(e164: e164, result: result),
      ));
      NativeCallerId.syncBlocked();
    } on ApiError catch (e) {
      if (e.code == 'limit_reached') {
        _points = (e.extra['points'] as num?)?.toInt() ?? _points;
        if (mounted) setState(() => _busy = false);
        await _offerExtraSearch((e.extra['cost'] as num?)?.toInt() ?? _searchCost);
        return;
      }
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Free searches are used up: offer one more for points, then search again.
  Future<void> _offerExtraSearch(int cost) async {
    final enough = _points >= cost;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('خلصت عمليات البحث المجانية'),
        content: Text(enough
            ? 'تحب تستخدم $cost ${cost == 1 ? 'نقطة' : 'نقاط'} علشان تبحث عن الرقم ده؟\nمعاك $_points نقطة.'
            : 'البحث الإضافي بـ $cost ${cost == 1 ? 'نقطة' : 'نقاط'}، ومعاك $_points بس.\n'
                'ادعي أصحابك علشان تكسب نقاط، أو اشترك في Pro للبحث بلا حدود.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('لأ')),
          if (enough)
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('استخدم النقاط'))
          else
            FilledButton(
              onPressed: () {
                Navigator.pop(ctx, false);
                _openInvite();
              },
              child: const Text('ادعي أصحابك'),
            ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final res = await Api.buySearch();
      setState(() => _points = (res['points'] as num?)?.toInt() ?? _points);
      await _search();
    } on ApiError catch (e) {
      _snack(e.message);
    }
  }

  Future<void> _push(Widget screen, {bool refresh = false}) async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));
    if (refresh) widget.onChanged();
  }

  void _openInvite() {
    if (widget.me['referral'] is! Map) return;
    _push(
      InviteScreen(
        referral: Map<String, dynamic>.from(widget.me['referral'] as Map),
        canEnterCode: widget.me['can_enter_code'] == true,
      ),
      refresh: true,
    );
  }

  Future<void> _openCallerId() async {
    final ready = _readyCount();
    if (_cid['role'] != true || ready.$1 < ready.$2) {
      await _push(const PermissionsScreen());
    } else {
      await _push(const CallerIdScreen());
    }
    _refreshCid();
  }

  /// (ready, total) caller ID settings.
  (int, int) _readyCount() {
    final keys = ['role', 'overlay', 'phoneState', 'notifications', 'battery'];
    return (keys.where((k) => _cid[k] == true).length, keys.length);
  }

  /// The referral bonus every N friends, e.g. (10, 10): +10 points every 10 friends.
  (int, int)? get _bonus {
    final rewards = ((widget.me['referral'] as Map?)?['rewards'] as List?) ?? const [];
    for (final r in rewards) {
      final m = r as Map;
      final every = (m['every_n'] as num?)?.toInt() ?? 1;
      if (every > 1) return (every, (m['amount'] as num?)?.toInt() ?? 0);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final b = Brand.of(context);
    final theme = Theme.of(context);
    final referral = widget.me['referral'] is Map ? widget.me['referral'] as Map : null;
    final (ready, total) = _readyCount();
    final cidOn = _cid['role'] == true;
    final bonus = _bonus;
    final nextIn = (referral?['next_reward_in'] as num?)?.toInt();

    return Scaffold(
      body: SafeArea(
        child: RefreshIndicator(
          // Pull down: fresh points and searches from the server.
          onRefresh: () async => widget.onChanged(),
          child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.zero,
          children: [
            // Brand header: logo, name, tagline, points.
            Container(
              decoration: BoxDecoration(color: b.bar, border: Border(bottom: BorderSide(color: b.border))),
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 14),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.asset('assets/branding/icon.png', width: 44, height: 44),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text.rich(
                          TextSpan(children: [
                            const TextSpan(text: 'Caller'),
                            TextSpan(text: 'Reveal', style: TextStyle(color: b.accent)),
                          ]),
                          textDirection: TextDirection.ltr,
                          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800, height: 1.2),
                        ),
                        Text('قبل ما ترد.. اعرف مين', style: TextStyle(fontSize: 12, color: b.muted)),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(color: b.greenSoft, borderRadius: BorderRadius.circular(999)),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.stars_rounded, size: 18, color: b.green),
                      const SizedBox(width: 4),
                      Text('$_points نقطة',
                          style: TextStyle(color: b.green, fontWeight: FontWeight.w800, fontSize: 14)),
                    ]),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Search
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _number,
                          keyboardType: TextInputType.phone,
                          textDirection: TextDirection.ltr,
                          style: const TextStyle(fontSize: 18),
                          decoration: const InputDecoration(
                            labelText: 'ابحث عن أي رقم',
                            hintText: '01001234567',
                          ),
                          onSubmitted: (_) => _busy ? null : _search(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 56,
                        height: 56,
                        child: FilledButton(
                          onPressed: _busy ? null : _search,
                          style: FilledButton.styleFrom(padding: EdgeInsets.zero),
                          child: _busy
                              ? const SizedBox(
                                  width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                              : const Icon(Icons.search, size: 26, semanticLabel: 'بحث'),
                        ),
                      ),
                    ],
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 6),
                    Text(_error!, style: TextStyle(color: b.red)),
                  ],
                  const SizedBox(height: 6),
                  Text(
                    _unlimited
                        ? 'بحث بلا حدود (Pro)'
                        : _left != null
                            ? 'باقي ${_left! < 0 ? 0 : _left} بحث مجاني النهارده، وبعدها كل بحث بـ $_searchCost ${_searchCost == 1 ? 'نقطة' : 'نقاط'}'
                            : '',
                    style: TextStyle(fontSize: 12, color: b.muted),
                  ),
                  const SizedBox(height: 14),

                  // Caller ID status
                  if (_cid['supported'] == true)
                    _Tile(
                      icon: cidOn && ready == total ? Icons.verified_user : Icons.shield_outlined,
                      iconColor: cidOn && ready == total ? b.green : b.amber,
                      iconBg: cidOn && ready == total ? b.greenSoft : b.surface2,
                      title: !cidOn
                          ? 'فعّل تمييز المتصل'
                          : ready == total
                              ? 'تمييز المتصل شغّال'
                              : 'كمّل إعدادات تمييز المتصل',
                      subtitle: '$ready من $total إعدادات جاهزة',
                      trailing: Text(ready == total ? 'الإعدادات' : 'كمّل',
                          style: TextStyle(color: b.accent, fontWeight: FontWeight.w800)),
                      onTap: _openCallerId,
                    ),

                  _Section('الحماية'),
                  Row(
                    children: [
                      Expanded(
                        child: _Square(
                          icon: Icons.block,
                          color: b.red,
                          bg: b.redSoft,
                          title: 'المحظورين',
                          subtitle: 'الأرقام اللي حظرتها',
                          onTap: () => widget.openTab(2),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _Square(
                          icon: Icons.visibility,
                          color: b.accent,
                          bg: b.blueSoft,
                          title: 'مين بحث عني',
                          subtitle: _isPro ? 'مجاني لـ Pro' : '$_whoCost نقاط',
                          onTap: () => _push(WhoSearchedScreen(me: widget.me), refresh: true),
                        ),
                      ),
                    ],
                  ),

                  _Section('اكسب نقاط'),
                  if (referral != null)
                    _Tile(
                      icon: Icons.group_add,
                      iconColor: b.green,
                      iconBg: b.greenSoft,
                      title: 'ادعي أصحابك',
                      subtitle: bonus != null && nextIn != null
                          ? 'فاضل $nextIn ${nextIn == 1 ? 'صديق' : 'أصدقاء'} على +${bonus.$2} نقاط إضافية'
                          : '${referral['joined'] ?? 0} صديق اشترك',
                      trailing: Text('+1 لكل صديق',
                          style: TextStyle(color: b.green, fontWeight: FontWeight.w800, fontSize: 13)),
                      onTap: _openInvite,
                    ),
                  if (!_isPro)
                    _Tile(
                      icon: Icons.ondemand_video,
                      iconColor: b.green,
                      iconBg: b.greenSoft,
                      title: 'اتفرج على إعلان',
                      subtitleWidget: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _adsLeft > 0
                                ? 'اتفرجت على ${_adsLimit - _adsLeft} من $_adsLimit النهارده · فاضل $_adsLeft'
                                : 'خلصت إعلانات النهارده ($_adsLimit من $_adsLimit)، ارجع بكرة',
                            style: TextStyle(fontSize: 12, color: b.muted),
                          ),
                          const SizedBox(height: 6),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(3),
                            child: LinearProgressIndicator(
                              value: _adsLimit == 0 ? 0 : (_adsLimit - _adsLeft) / _adsLimit,
                              minHeight: 6,
                              color: b.green,
                              backgroundColor: b.surface2,
                            ),
                          ),
                        ],
                      ),
                      trailing: _adBusy
                          ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                          : Text('+${widget.me['points_per_ad'] ?? 1} نقطة',
                              style: TextStyle(color: b.green, fontWeight: FontWeight.w800, fontSize: 13)),
                      onTap: _adsLeft > 0 && !_adBusy ? _watchAd : null,
                    ),
                  const SizedBox(height: 4),
                  Text(
                    'وكمان: لما تعلّم ✓ على اسم ويتأكد، تكسب +${widget.me['points_per_confirm'] ?? 2} نقطة.',
                    style: theme.textTheme.bodySmall?.copyWith(color: b.muted),
                  ),

                  if (!_isPro) ...[
                    const SizedBox(height: 16),
                    Material(
                      color: b.accent,
                      borderRadius: BorderRadius.circular(16),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: () => widget.openTab(3),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                          child: Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                                decoration: BoxDecoration(
                                    color: b.onAccent, borderRadius: BorderRadius.circular(999)),
                                child: Text('PRO',
                                    style: TextStyle(
                                        color: b.accent, fontWeight: FontWeight.w800, fontSize: 13)),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text('بحث بلا حدود ومن غير إعلانات',
                                    style: TextStyle(
                                        color: b.onAccent, fontWeight: FontWeight.w700, fontSize: 15)),
                              ),
                              Icon(Icons.chevron_left, color: b.onAccent),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
        ),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.title);
  final String title;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 18, 4, 6),
        child: Text(title,
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: Brand.of(context).muted)),
      );
}

/// A row card: colored icon, title, subtitle, something at the end.
class _Tile extends StatelessWidget {
  const _Tile({
    required this.icon,
    required this.iconColor,
    required this.iconBg,
    required this.title,
    this.subtitle,
    this.subtitleWidget,
    this.trailing,
    this.onTap,
  });

  final IconData icon;
  final Color iconColor, iconBg;
  final String title;
  final String? subtitle;
  final Widget? subtitleWidget;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final b = Brand.of(context);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(color: iconBg, borderRadius: BorderRadius.circular(12)),
                child: Icon(icon, color: iconColor, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                    if (subtitleWidget != null)
                      subtitleWidget!
                    else if (subtitle != null)
                      Text(subtitle!, style: TextStyle(fontSize: 12, color: b.muted)),
                  ],
                ),
              ),
              if (trailing != null) ...[const SizedBox(width: 8), trailing!],
            ],
          ),
        ),
      ),
    );
  }
}

/// A square card in a two-column row.
class _Square extends StatelessWidget {
  const _Square({
    required this.icon,
    required this.color,
    required this.bg,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final Color color, bg;
  final String title, subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final b = Brand.of(context);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(10)),
                child: Icon(icon, color: color, size: 22),
              ),
              const SizedBox(height: 10),
              Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
              Text(subtitle, style: TextStyle(fontSize: 12, color: b.muted)),
            ],
          ),
        ),
      ),
    );
  }
}
