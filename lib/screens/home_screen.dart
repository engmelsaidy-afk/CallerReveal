import 'package:flutter/material.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../ads.dart';
import '../api.dart';
import '../logger.dart';
import '../native.dart';
import '../phone_utils.dart';
import 'account_screen.dart';
import 'caller_id_screen.dart';
import 'blocks_screen.dart';
import 'invite_screen.dart';
import 'number_screen.dart';
import 'permissions_screen.dart';
import 'phone_screen.dart';
import 'pro_screen.dart';
import 'who_searched_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.me, required this.onChanged});

  final Map<String, dynamic> me;
  final VoidCallback onChanged;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  final _number = TextEditingController();
  late int? _left = widget.me['searches_left'] as int?;
  late int _points = (widget.me['points'] as num?)?.toInt() ?? 0;
  bool _busy = false;
  String? _error;
  late int _adsLeft = (widget.me['ads_left'] as num?)?.toInt() ?? 0;
  bool _adBusy = false;
  Map<String, dynamic> _cid = const {};

  bool get _unlimited => widget.me['unlimited'] == true;
  bool get _isPro => widget.me['pro_plan'] != null;
  int get _searchCost =>
      ((widget.me['costs'] as Map?)?['extra_search'] as num?)?.toInt() ?? 1;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    NativeCallerId.sync();
    _refreshCid();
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
      _refreshCid();
      _openPendingNumber();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _number.dispose();
    super.dispose();
  }

  /// Opened from "who called you? add the name": show that number, ready to add a name.
  Future<void> _openPendingNumber() async {
    final e164 = await NativeCallerId.takePendingNumber();
    final action = await NativeCallerId.takePendingAction();
    if (e164 == null || !mounted) return;
    Log.add('opened from add-name notification');
    Map<String, dynamic> result;
    try {
      result = await Api.view(e164);
    } catch (_) {
      result = const {'has_data': false};
    }
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => NumberScreen(e164: e164, result: result, addName: action == 'add_name'),
    ));
  }

  Future<void> _refreshCid() async {
    final st = await NativeCallerId.status();
    if (mounted) setState(() => _cid = st);
  }

  // First time after sign-in: the permissions screen (once).
  Future<void> _onboard() async {
    final st = await NativeCallerId.status();
    if (!mounted || st['supported'] != true || st['onboarded'] == true) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PermissionsScreen()));
    _refreshCid();
  }

  Future<void> _openPermissions() async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PermissionsScreen()));
    _refreshCid();
  }

  // "Last call checked: 3:40 PM - name shown" (helps when a call isn't identified).
  String _lastCall() {
    final t = (_cid['lastTime'] as num?)?.toInt() ?? 0;
    if (t == 0) return '\nلسه مفيش مكالمة اتفحصت.';
    final d = DateTime.fromMillisecondsSinceEpoch(t);
    final hh = d.hour % 12 == 0 ? 12 : d.hour % 12;
    final time = '${d.day}/${d.month} $hh:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'ص' : 'م'}';
    final r = (_cid['lastResult'] as String?) ?? '';
    final what = switch (r) {
      'shown' => 'ظهر الاسم',
      'no_data' => 'مفيش بيانات للرقم',
      'blocked' => 'اتحظرت',
      'hidden_number' => 'رقم مخفي',
      'not_configured' => 'محتاج تفتح التطبيق مرة',
      'server_error' => 'السيرفر ما ردش',
      'started' => 'ما كملش',
      _ => r.startsWith('network_error') ? 'مفيش إنترنت' : r,
    };
    return '\nآخر مكالمة اتفحصت: $time · $what';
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

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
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

  void _push(Widget screen, {bool refresh = false}) async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));
    if (refresh) widget.onChanged();
  }

  Future<void> _openBlocks() async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const BlocksScreen()));
    NativeCallerId.syncBlocked();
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

  Future<void> _signOut() async {
    await NativeCallerId.clear();
    try {
      await GoogleSignIn().signOut();
    } catch (_) {}
    await Supabase.instance.client.auth.signOut();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final photo = widget.me['photo_url'] as String?;
    final referral = widget.me['referral'] is Map ? widget.me['referral'] as Map : null;

    return Scaffold(
      appBar: AppBar(
        title: const Text('CallerReveal'),
        actions: [
          PopupMenuButton<String>(
            onSelected: (v) {
              switch (v) {
                case 'account':
                  _push(AccountScreen(me: widget.me), refresh: true);
                case 'who':
                  _push(WhoSearchedScreen(me: widget.me), refresh: true);
                case 'blocks':
                  _openBlocks();
                case 'pro':
                  _push(ProScreen(me: widget.me), refresh: true);
                case 'out':
                  _signOut();
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'account', child: Text('حسابي وصورتي')),
              PopupMenuItem(value: 'who', child: Text('مين بحث عن رقمي')),
              PopupMenuItem(value: 'blocks', child: Text('الأرقام المحظورة')),
              PopupMenuItem(value: 'pro', child: Text('CallerReveal Pro')),
              PopupMenuItem(value: 'out', child: Text('تسجيل خروج')),
            ],
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 26,
                backgroundImage: photo != null ? NetworkImage(photo) : null,
                child: photo == null ? const Icon(Icons.person) : null,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Flexible(
                        child: Text('أهلًا ${widget.me['display_name']}',
                            style: theme.textTheme.titleLarge, overflow: TextOverflow.ellipsis),
                      ),
                      if (_isPro) ...[
                        const SizedBox(width: 6),
                        const Chip(label: Text('PRO'), visualDensity: VisualDensity.compact),
                      ],
                    ]),
                    Text('معاك $_points نقطة', style: theme.textTheme.bodySmall),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
          TextField(
            controller: _number,
            keyboardType: TextInputType.phone,
            textDirection: TextDirection.ltr,
            decoration: InputDecoration(
              labelText: 'دوّر على رقم',
              hintText: '01001234567',
              border: const OutlineInputBorder(),
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _busy
                  ? const Padding(
                      padding: EdgeInsets.all(12),
                      child: SizedBox(
                          height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                    )
                  : IconButton(icon: const Icon(Icons.arrow_forward), onPressed: _search),
            ),
            onSubmitted: (_) => _busy ? null : _search(),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
          ],
          const SizedBox(height: 8),
          if (_unlimited)
            Text('بحث بلا حدود (Pro)', style: theme.textTheme.bodySmall)
          else if (_left != null)
            Text(
                'باقي ليك ${_left! < 0 ? 0 : _left} بحث مجاني النهارده، '
                'وبعدها كل بحث بـ $_searchCost ${_searchCost == 1 ? 'نقطة' : 'نقاط'}',
                style: theme.textTheme.bodySmall),
          const SizedBox(height: 24),
          if (_cid['supported'] == true)
            Card(
              color: _cid['role'] == true ? null : theme.colorScheme.primaryContainer,
              child: ListTile(
                leading: const Icon(Icons.phone_in_talk),
                title: const Text('تمييز المتصل وحظر المكالمات'),
                subtitle: Text(_cid['role'] == true
                    ? 'شغال ✓ الاسم بيظهر وقت المكالمة، والمحظورين بيترفضوا.${_lastCall()}'
                    : 'فعّلها علشان تعرف مين بيتصل وقت الرنة، وتترفض مكالمات المحظورين.'),
                trailing: _cid['role'] != true
                    ? FilledButton(onPressed: _openPermissions, child: const Text('فعّل'))
                    : (_cid['overlay'] == false || _cid['phoneState'] == false)
                        ? TextButton(
                            onPressed: _openPermissions,
                            child: const Text('كمّل\nالإعدادات', textAlign: TextAlign.center),
                          )
                        : const Icon(Icons.chevron_left),
                onTap: _cid['role'] == true
                    ? () async {
                        await Navigator.of(context)
                            .push(MaterialPageRoute(builder: (_) => const CallerIdScreen()));
                        _refreshCid();
                      }
                    : null,
              ),
            ),
          if (!_isPro)
            Card(
              child: ListTile(
                leading: const Icon(Icons.ondemand_video),
                title: Text('شوف إعلان واكسب ${widget.me['points_per_ad'] ?? 1} نقطة'),
                subtitle: Text(_adsLeft > 0
                    ? 'باقي $_adsLeft إعلان النهارده'
                    : 'خلصت إعلانات النهارده، ارجع بكرة'),
                trailing: _adBusy
                    ? const SizedBox(
                        width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.play_circle_outline),
                enabled: _adsLeft > 0 && !_adBusy,
                onTap: _watchAd,
              ),
            ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.visibility),
              title: const Text('مين بحث عن رقمي'),
              subtitle: Text(_isPro ? 'مجاني لمشتركين Pro' : 'اعرف أسامي الناس اللي دوّروا على رقمك'),
              trailing: const Icon(Icons.chevron_left),
              onTap: () => _push(WhoSearchedScreen(me: widget.me), refresh: true),
            ),
          ),
          if (referral != null)
            Card(
              child: ListTile(
                leading: const Icon(Icons.group_add),
                title: const Text('ادعي أصحابك واكسب نقاط'),
                subtitle: Text('${referral['joined'] ?? 0} صديق اشترك'),
                trailing: const Icon(Icons.chevron_left),
                onTap: _openInvite,
              ),
            ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.block),
              title: const Text('الأرقام المحظورة'),
              trailing: const Icon(Icons.chevron_left),
              onTap: _openBlocks,
            ),
          ),
          if (!_isPro)
            Card(
              child: ListTile(
                leading: const Icon(Icons.workspace_premium),
                title: const Text('CallerReveal Pro'),
                subtitle: const Text('بحث بلا حدود، من غير إعلانات، وبحث مخفي'),
                trailing: const Icon(Icons.chevron_left),
                onTap: () => _push(ProScreen(me: widget.me), refresh: true),
              ),
            ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('اكسب نقاط', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 8),
                  const Text(
                    'شوف إعلان، أو ادعي أصحابك، أو أكّد أسماء الأرقام بـ ✓. '
                    'ونقاطك تستخدمها في البحث بعد ما المجاني يخلص، وفي "مين بحث عن رقمي".',
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
