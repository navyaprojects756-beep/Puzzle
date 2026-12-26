import 'dart:async';
import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
// Flutter's current stable SDK reports a transitional deprecation notice for
// Material widgets; Material remains the supported app UI library here.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:image_picker/image_picker.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'firebase_options.dart';
import 'league_service.dart';
import 'puzzle_library_service.dart';

const _liveBannerAdUnitId = 'ca-app-pub-1576323496454556/9247133655';
const _liveInterstitialAdUnitId = 'ca-app-pub-1576323496454556/9070592577';
const _testBannerAdUnitId = 'ca-app-pub-3940256099942544/9214589741';
const _testInterstitialAdUnitId = 'ca-app-pub-3940256099942544/1033173712';
final _rootNavigatorKey = GlobalKey<NavigatorState>();

@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
}

// Live units are enabled for the requested emulator testing. Do not click live ads.

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  await MobileAds.instance.initialize();
  await AdService.initializeDeviceAdMode();
  FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler);
  final packageInfo = await PackageInfo.fromPlatform();
  AdService.buildLabel = 'v${packageInfo.version}+${packageInfo.buildNumber}';
  AdService.loadInterstitial();
  runApp(const PuzzleLeagueApp());
  NotificationService.initialize();
}

class NotificationService {
  static final gameScreenActive = ValueNotifier<bool>(false);
  static bool _started = false;
  static Future<void> initialize() async {
    if (_started) return;
    _started = true;
    try {
      debugPrint('FCM initialization started');
      final messaging = FirebaseMessaging.instance;
      try {
        await messaging.requestPermission(alert: true, badge: true, sound: true)
            .timeout(const Duration(seconds: 8));
      } catch (error) {
        debugPrint('FCM permission request skipped: $error');
      }
      final token = await messaging.getToken()
          .timeout(const Duration(seconds: 12));
      debugPrint('FCM token available=${token != null}');
      if (token != null) await LeagueService.instance.registerFcmToken(token);
      messaging.onTokenRefresh.listen(LeagueService.instance.registerFcmToken);
      FirebaseMessaging.onMessageOpenedApp.listen((_) => _openNotifications());
      final initialMessage = await messaging.getInitialMessage();
      if (initialMessage != null) {
        Future<void>.delayed(const Duration(milliseconds: 500), _openNotifications);
      }
    } catch (error, stack) {
      debugPrint('FCM initialization failed: $error');
      debugPrintStack(stackTrace: stack);
    }
  }

  static void _openNotifications() {
    final navigator = _rootNavigatorKey.currentState;
    if (navigator == null) return;
    navigator.push(MaterialPageRoute(builder: (_) => const NotificationsPage()));
  }
}

class AdService {
  static String buildLabel = 'build unknown';
  static InterstitialAd? _interstitial;
  static bool _isLoadingInterstitial = false;
  static bool _isEmulator = true;

  static String get bannerAdUnitId =>
      _isEmulator ? _testBannerAdUnitId : _liveBannerAdUnitId;
  static String get interstitialAdUnitId =>
      _isEmulator ? _testInterstitialAdUnitId : _liveInterstitialAdUnitId;

  static bool get isEmulator => _isEmulator;

  static Future<void> initializeDeviceAdMode() async {
    try {
      _isEmulator =
          await const MethodChannel('com.cheritech.puzzleleague/device')
                  .invokeMethod<bool>('isEmulator') ??
              true;
    } catch (_) {
      // Fail safe to test ads if device detection is unavailable.
      _isEmulator = true;
    }
  }

  static void loadInterstitial() {
    if (_isLoadingInterstitial || _interstitial != null) return;
    _isLoadingInterstitial = true;
    InterstitialAd.load(
      adUnitId: interstitialAdUnitId,
      request: const AdRequest(),
      adLoadCallback: InterstitialAdLoadCallback(
        onAdLoaded: (ad) {
          _isLoadingInterstitial = false;
          _interstitial = ad;
        },
        onAdFailedToLoad: (_) {
          _isLoadingInterstitial = false;
          _interstitial = null;
          Future<void>.delayed(const Duration(seconds: 3), loadInterstitial);
        },
      ),
    );
  }

  static Future<void> showInterstitial({VoidCallback? onComplete}) async {
    final ad = _interstitial;
    _interstitial = null;
    if (ad == null) {
      loadInterstitial();
      for (var i = 0; i < 16 && _interstitial == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      final loadedAd = _interstitial;
      _interstitial = null;
      if (loadedAd != null) {
        return _showLoadedInterstitial(loadedAd, onComplete);
      }
      onComplete?.call();
      return;
    }
    return _showLoadedInterstitial(ad, onComplete);
  }

  static Future<void> _showLoadedInterstitial(
      InterstitialAd ad, VoidCallback? onComplete) async {
    final completed = Completer<void>();
    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (ad) {
        ad.dispose();
        loadInterstitial();
        onComplete?.call();
        completed.complete();
      },
      onAdFailedToShowFullScreenContent: (ad, _) {
        ad.dispose();
        loadInterstitial();
        onComplete?.call();
        completed.complete();
      },
    );
    ad.show();
    await completed.future;
  }
}

class NotificationOverlay extends StatefulWidget {
  const NotificationOverlay({super.key, required this.child});

  final Widget child;

  @override
  State<NotificationOverlay> createState() => _NotificationOverlayState();
}

class _NotificationOverlayState extends State<NotificationOverlay> {
  StreamSubscription<List<Map<String, dynamic>>>? _subscription;
  final Set<String> _knownIds = {};
  bool _initialSnapshotLoaded = false;
  Map<String, dynamic>? _popup;
  Timer? _popupTimer;
  Timer? _pollTimer;
  bool _dialogOpen = false;
  final Set<String> _dismissedDialogIds = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _subscription = LeagueService.instance.notifications().listen(_onItems);
      _refreshPending();
      _pollTimer = Timer.periodic(const Duration(seconds: 4), (_) {
        _refreshPending();
      });
    });
  }

  Future<void> _refreshPending() async {
    try {
      final items = await LeagueService.instance.pendingNotifications();
      debugPrint('NOTIFICATION_POLL success count=${items.length} ids=${items.map((item) => item['id']).toList()}');
      if (items.isNotEmpty) {
        _onItems(items);
        if (_popup == null && !NotificationService.gameScreenActive.value && mounted) {
          debugPrint('NOTIFICATION_POPUP render id=${items.first['id']}');
          setState(() => _popup = items.first);
        }
        _showPendingDialog(items.first);
      }
    } catch (error, stack) {
      debugPrint('NOTIFICATION_POLL failed: $error');
      debugPrintStack(stackTrace: stack);
      // Firestore stream remains the primary notification source.
    }
  }

  Future<void> _showPendingDialog(Map<String, dynamic> item) async {
    final id = item['id'] as String?;
    debugPrint('NOTIFICATION_DIALOG attempt id=$id open=$_dialogOpen dismissed=${id == null ? false : _dismissedDialogIds.contains(id)}');
    if (id == null || _dialogOpen || _dismissedDialogIds.contains(id) ||
        NotificationService.gameScreenActive.value || !mounted) return;
    _dialogOpen = true;
    final type = item['type'] as String? ?? '';
    final payload = Map<String, dynamic>.from(item['payload'] as Map? ?? {});
    await showDialog<void>(
      context: _rootNavigatorKey.currentState?.context ?? context,
      barrierDismissible: false,
      builder: (dialogContext) {
        var busy = false;
        String? errorMessage;
        final senderName = payload['senderName'] as String?;
        final senderHandle = payload['senderHandle'] as String?;
        return StatefulBuilder(builder: (context, setDialogState) {
          Future<void> respond(bool accept) async {
            debugPrint('NOTIFICATION_ACTION start type=$type accept=$accept payload=$payload');
            setDialogState(() => busy = true);
            try {
              LeagueInfo? joinedLeague;
              if (type == 'friend_request') {
                await LeagueService.instance.respondFriendRequest(
                    payload['requestId'] as String, accept);
              } else if (type == 'league_invite') {
                joinedLeague = await LeagueService.instance.respondLeagueInvite(
                    payload['inviteId'] as String, accept);
              }
              if (dialogContext.mounted) Navigator.of(dialogContext).pop();
              if (joinedLeague != null) {
                await Future<void>.delayed(const Duration(milliseconds: 150));
                _rootNavigatorKey.currentState?.push(MaterialPageRoute(
                    builder: (_) => LeagueLobbyPage(league: joinedLeague!)));
              }
            } catch (error) {
              debugPrint('NOTIFICATION_ACTION failed: $error');
              if (dialogContext.mounted) {
                setDialogState(() {
                  busy = false;
                  errorMessage = 'Could not complete this request. Please try again.';
                });
              }
            } finally {
              if (dialogContext.mounted && errorMessage == null) {
                setDialogState(() => busy = false);
              }
            }
          }

          return Dialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Row(children: [
                  CircleAvatar(
                    radius: 25,
                    backgroundColor: const Color(0xffeadcff),
                    child: Icon(type == 'friend_request'
                        ? Icons.person_add_alt_1_rounded
                        : Icons.mail_rounded),
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: Text(
                    type == 'friend_request' ? 'Follow request' : 'League invitation',
                    style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
                  )),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: busy ? null : () {
                      _dismissedDialogIds.add(id);
                      Navigator.of(dialogContext).pop();
                    },
                    icon: const Icon(Icons.close),
                  ),
                ]),
                if (senderName != null && type == 'friend_request') ...[
                  const SizedBox(height: 22),
                  Text(senderName,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
                  if (senderHandle != null && senderHandle.isNotEmpty)
                    Text('@$senderHandle',
                        style: const TextStyle(color: Color(0xff6d45b2), fontWeight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  const Text('wants to follow you.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 15, color: Color(0xff5c4772))),
                ] else ...[
                  const SizedBox(height: 22),
                  Text(item['body'] as String? ?? '', textAlign: TextAlign.center),
                ],
                if (errorMessage != null) ...[
                  const SizedBox(height: 12),
                  Text(errorMessage!, textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.red, fontSize: 13)),
                ],
                const SizedBox(height: 22),
                if (type == 'friend_request' || type == 'league_invite') ...[
                  SizedBox(width: double.infinity, height: 52,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: busy ? null : () {
                        debugPrint('NOTIFICATION_TAP accept');
                        respond(true);
                      },
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: busy ? const Color(0xffb8add1) : const Color(0xff6d57a0),
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: Center(child: busy
                            ? const SizedBox(width: 20, height: 20,
                                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                            : Text(type == 'league_invite' ? 'Accept and join' : 'Accept follow',
                                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700))),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(width: double.infinity, height: 48,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: busy ? null : () {
                        debugPrint('NOTIFICATION_TAP decline');
                        respond(false);
                      },
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          border: Border.all(color: const Color(0xff81769a)),
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: const Center(child: Text('Decline',
                            style: TextStyle(color: Color(0xff6d57a0), fontWeight: FontWeight.w700))),
                      ),
                    ),
                  ),
                ],
              ]),
            ),
          );
        });
      },
    );
    _dialogOpen = false;
    _dismissedDialogIds.add(id);
  }

  void _onItems(List<Map<String, dynamic>> items) {
    debugPrint('NOTIFICATION_ITEMS count=${items.length} initial=$_initialSnapshotLoaded game=${NotificationService.gameScreenActive.value}');
    if (!_initialSnapshotLoaded) {
      _initialSnapshotLoaded = true;
      _knownIds.addAll(items.map((item) => item['id'] as String));
      final unread = items.where((item) => item['read'] != true).toList();
      if (unread.isNotEmpty && !NotificationService.gameScreenActive.value && mounted) {
        setState(() => _popup = unread.first);
      }
      return;
    }
    final fresh = items.where((item) => !_knownIds.contains(item['id'])).toList();
    _knownIds.addAll(items.map((item) => item['id'] as String));
    if (fresh.isEmpty || NotificationService.gameScreenActive.value || !mounted) return;
    setState(() => _popup = fresh.first);
  }

  Future<void> _respondToPopup(bool accept) async {
    final popup = _popup;
    if (popup == null) return;
    final type = popup['type'] as String? ?? '';
    final payload = Map<String, dynamic>.from(popup['payload'] as Map? ?? {});
    try {
      if (type == 'friend_request') {
        await LeagueService.instance.respondFriendRequest(
            payload['requestId'] as String, accept);
      } else if (type == 'league_invite') {
        await LeagueService.instance.respondLeagueInvite(
            payload['inviteId'] as String, accept);
      }
    } finally {
      if (mounted) setState(() => _popup = null);
    }
  }

  @override
  void dispose() {
    _popupTimer?.cancel();
    _pollTimer?.cancel();
    _subscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Notifications use the modal route created by _showPendingDialog. Keep
    // this wrapper transparent so it cannot sit above the dialog and consume
    // its pointer events.
    return widget.child;
  }
}

class PuzzleLeagueApp extends StatelessWidget {
  const PuzzleLeagueApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: _rootNavigatorKey,
      title: 'Puzzle League',
      debugShowCheckedModeBanner: false,
      builder: (context, child) => Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xffcfeaff), Color(0xfff5e5ff), Color(0xfffff4ff)],
            stops: [0, .42, 1],
          ),
        ),
        child: NotificationOverlay(child: child ?? const SizedBox.shrink()),
      ),
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff8b5cf6)),
        useMaterial3: true,
        scaffoldBackgroundColor: Colors.transparent,
        textTheme: const TextTheme(
          headlineMedium:
              TextStyle(color: Color(0xff241044), fontWeight: FontWeight.w900),
          headlineSmall:
              TextStyle(color: Color(0xff241044), fontWeight: FontWeight.w900),
          titleLarge:
              TextStyle(color: Color(0xff241044), fontWeight: FontWeight.w900),
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: Colors.transparent,
          elevation: 0,
          centerTitle: false,
          titleTextStyle: TextStyle(
              color: Color(0xff241044),
              fontSize: 25,
              fontWeight: FontWeight.w900,
              letterSpacing: -.5),
        ),
        cardTheme: CardThemeData(
          elevation: 0,
          margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.all(Radius.circular(24))),
        ),
        inputDecorationTheme: const InputDecorationTheme(
          filled: true,
          fillColor: Color(0xffffffff),
          border: OutlineInputBorder(
              borderRadius: BorderRadius.all(Radius.circular(18)),
              borderSide: BorderSide.none),
          enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.all(Radius.circular(18)),
              borderSide: BorderSide.none),
          focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.all(Radius.circular(18)),
              borderSide: BorderSide(width: 2, color: Color(0xff8b5cf6))),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(54),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          ),
        ),
      ),
      home: const AppHomePage(),
    );
  }
}

class AppHomePage extends StatefulWidget {
  const AppHomePage({super.key});

  @override
  State<AppHomePage> createState() => _AppHomePageState();
}

class _AppHomePageState extends State<AppHomePage> {
  String? _sessionUsername;
  String? _sessionDisplayName;
  final _usernameController = TextEditingController();

  @override
  void dispose() {
    _usernameController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _warmUsername();
  }

  Future<void> _warmUsername() async {
    try {
      final profile = await LeagueService.instance.currentProfile();
      if (mounted && profile != null) {
        setState(() {
          _sessionUsername = profile['handle'];
          _sessionDisplayName = profile['displayName'];
        });
      }
    } catch (_) {
      // The username prompt or league action will handle this if needed.
    }
  }

  Future<void> _openMode(Widget page) async {
    String? username = _sessionUsername;
    if (username == null) {
      try {
        username = await LeagueService.instance.currentUsername().timeout(
              const Duration(seconds: 6),
              onTimeout: () => null,
            );
      } catch (error) {
        // A missing Firebase profile must not block the first-run name prompt.
        // Solo mode can continue locally even when the league backend is not
        // configured or temporarily unavailable; League mode will still
        // validate the name when it creates or joins a league.
        username = null;
      }
    }
    if (!mounted) return;
    if (username == null) {
      final controller = _usernameController;
      controller.clear();
      final chosen = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AlertDialog(
          backgroundColor: const Color(0xfffff5ff),
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(30)),
          title: Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: const BoxDecoration(
                    color: Color(0xff6d45b2), shape: BoxShape.circle),
                child: const Icon(Icons.person_rounded,
                    color: Colors.white, size: 27),
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Text('Choose your friendly name',
                    style: TextStyle(
                        color: Color(0xff241044),
                        fontSize: 20,
                        fontWeight: FontWeight.w900)),
              ),
            ],
          ),
          content: TextField(
            controller: controller,
            autofocus: true,
            maxLength: 30,
            textCapitalization: TextCapitalization.none,
            decoration: const InputDecoration(
              labelText: 'Friendly name',
              hintText: '3–10 letters or numbers',
              helperText: 'This name is shown to other players.',
              prefixIcon: Icon(Icons.person_outline_rounded),
              counterText: '',
            ),
          ),
          actions: [
            FilledButton(
              onPressed: () async {
                final value = controller.text.trim();
                if (value.length < 2 || value.length > 30) {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                      content: Text('Use 3–10 letters or numbers.')));
                  return;
                }
                try {
                  await LeagueService.instance.saveUsername(value).timeout(
                        const Duration(seconds: 8),
                      );
                  _sessionUsername = value;
                  if (dialogContext.mounted)
                    Navigator.pop(dialogContext, value);
                } catch (error) {
                  if (dialogContext.mounted) {
                    if (page is PuzzleHomePage) {
                      _sessionUsername = value;
                      Navigator.pop(dialogContext, value);
                    } else {
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                          content: Text(
                              'That username is unavailable. Try another 3–10 character name.')));
                    }
                  }
                }
              },
              child: const Text('Continue'),
            ),
          ],
        ),
      );
      if (chosen == null || !mounted) return;
    }
    Navigator.push(
      context,
      PageRouteBuilder(
        pageBuilder: (_, animation, __) => page,
        transitionDuration: const Duration(milliseconds: 300),
        reverseTransitionDuration: const Duration(milliseconds: 220),
        transitionsBuilder: (_, animation, __, child) {
          final curved = CurvedAnimation(
              parent: animation, curve: Curves.easeOutCubic);
          return FadeTransition(
            opacity: curved,
            child: ScaleTransition(
              scale: Tween<double>(begin: .97, end: 1).animate(curved),
              child: child,
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xffcfeaff), Color(0xfff5e5ff), Color(0xfffff4ff)],
          stops: [0, .42, 1],
        ),
      ),
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          titleSpacing: 20,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Puzzle League',
                  style: TextStyle(
                      color: Color(0xff241044),
                      fontSize: 26,
                      fontWeight: FontWeight.w900,
                      letterSpacing: -.6,
                      shadows: [
                        Shadow(
                            color: Color(0x33000000),
                            blurRadius: 1,
                            offset: Offset(0, 2))
                      ])),
              if (_sessionDisplayName != null)
                Text(_sessionDisplayName!,
                    style: const TextStyle(
                        color: Color(0xff4f4160),
                        fontSize: 12,
                        fontWeight: FontWeight.w700)),
              if (_sessionUsername != null)
                Text('@${_sessionUsername!}',
                    style: const TextStyle(
                        color: Color(0xff6d45b2),
                        fontSize: 12,
                        fontWeight: FontWeight.w700)),
            ],
          ),
          actions: [
            IconButton(
              tooltip: 'My profile',
              icon: const Icon(Icons.account_circle_outlined),
              onPressed: () async {
                await Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => const ProfilePage()));
                _warmUsername();
              },
            ),
            IconButton(
              tooltip: 'Notifications',
              icon: const Icon(Icons.notifications_outlined),
              onPressed: () => Navigator.push(context,
                  MaterialPageRoute(builder: (_) => const NotificationsPage())),
            ),
          ],
        ),
        body: SafeArea(
          child: Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0xffdceeff),
                  Color(0xfff5e5ff),
                  Color(0xfffff4ff)
                ],
                stops: [0, .42, 1],
              ),
            ),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(18, 4, 18, 24),
              children: [
                _HomeHero(),
                const SizedBox(height: 26),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Text('✦',
                        style:
                            TextStyle(color: Color(0xffffbb00), fontSize: 22)),
                    const SizedBox(width: 8),
                    Text('Choose Your Game',
                        style: Theme.of(context)
                            .textTheme
                            .headlineSmall
                            ?.copyWith(
                                fontSize: 29,
                                height: 1,
                                fontWeight: FontWeight.w900,
                                letterSpacing: -.7,
                                color: const Color(0xff241044),
                                shadows: const [
                              Shadow(
                                  color: Color(0x33000000),
                                  blurRadius: 1,
                                  offset: Offset(0, 2))
                            ])),
                    const SizedBox(width: 8),
                    const Text('✦',
                        style:
                            TextStyle(color: Color(0xffffbb00), fontSize: 22)),
                  ],
                ),
                const SizedBox(height: 8),
                const Center(
                  child: Text('Play at your own pace or compete with friends!',
                      style: TextStyle(
                          color: Color(0xff5c4772),
                          fontSize: 15,
                          fontWeight: FontWeight.w600)),
                ),
                const SizedBox(height: 22),
                _ModeCard(
                  icon: Icons.extension_rounded,
                  title: 'Solo Play',
                  description: 'Use a personal image and solve privately.',
                  colors: const [Color(0xff08bde8), Color(0xff27d9d0)],
                  onTap: () => _openMode(const PuzzleHomePage()),
                ),
                const SizedBox(height: 16),
                _ModeCard(
                  icon: Icons.emoji_events_rounded,
                  title: 'League Competition',
                  description: 'Create or join a shared puzzle competition.',
                  colors: const [Color(0xff8f25f5), Color(0xffd52cff)],
                  onTap: () => _openMode(const LeagueSetupPage()),
                ),
              ],
            ),
          ),
        ),
        bottomNavigationBar: const _BannerAdArea(),
      ),
    );
  }
}

class ProfilePage extends StatefulWidget {
  const ProfilePage({super.key});

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  final _nameController = TextEditingController();
  String? _handle;
  bool _loading = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _loadProfile();
  }

  Future<void> _loadProfile() async {
    try {
      final profile = await LeagueService.instance.currentProfile();
      if (!mounted) return;
      setState(() {
        _handle = profile?['handle'];
        _nameController.text = profile?['displayName'] ?? '';
        _loading = false;
      });
    } catch (error) {
      if (mounted) {
        setState(() => _loading = false);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  Future<void> _save() async {
    final name = _nameController.text.trim();
    if (name.length < 2 || name.length > 30) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Friendly name must be 2 to 30 characters.')));
      return;
    }
    setState(() => _saving = true);
    try {
      await LeagueService.instance.saveUsername(name);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Profile updated.')));
        await _loadProfile();
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('My profile')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(20),
              children: [
                const CircleAvatar(
                    radius: 42,
                    child: Icon(Icons.person, size: 44)),
                const SizedBox(height: 16),
                TextField(
                  controller: _nameController,
                  maxLength: 30,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                      labelText: 'Friendly name',
                      helperText: 'This name can be changed anytime.',
                      border: OutlineInputBorder()),
                ),
                const SizedBox(height: 14),
                InputDecorator(
                  decoration: const InputDecoration(
                      labelText: 'Unique username',
                      helperText:
                          'This permanent handle is used for search and invites.',
                      border: OutlineInputBorder()),
                  child: Text(_handle == null ? '' : '@$_handle'),
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: _saving ? null : _save,
                  icon: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.save_outlined),
                  label: Text(_saving ? 'Saving...' : 'Save profile'),
                ),
              ],
            ),
    );
  }
}

class NotificationsPage extends StatefulWidget {
  const NotificationsPage({super.key});

  @override
  State<NotificationsPage> createState() => _NotificationsPageState();
}

class _NotificationsPageState extends State<NotificationsPage> {
  final Set<String> _processing = {};

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Notifications')),
      body: StreamBuilder<List<Map<String, dynamic>>>(
        stream: LeagueService.instance.notifications(),
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(child: Text('Could not load notifications: ${snapshot.error}'));
          }
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final items = snapshot.data!;
          if (items.isEmpty) {
            return const Center(child: Text('No notifications yet.'));
          }
          return ListView.separated(
            padding: const EdgeInsets.all(16),
            itemCount: items.length,
            separatorBuilder: (_, __) => const SizedBox(height: 10),
            itemBuilder: (context, index) {
              final item = items[index];
              final type = item['type'] as String? ?? '';
              final payload = Map<String, dynamic>.from(item['payload'] as Map? ?? {});
              final isFriend = type == 'friend_request';
              final isInvite = type == 'league_invite';
              return Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(item['title'] as String? ?? 'Notification',
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 5),
                    Text(item['body'] as String? ?? ''),
                    if (isFriend) ...[
                      const SizedBox(height: 10),
                      Row(children: [
                        FilledButton(
                          onPressed: _processing.contains(item['id'])
                              ? null
                              : () async {
                            setState(() => _processing.add(item['id'] as String));
                            await LeagueService.instance.respondFriendRequest(
                                payload['requestId'] as String, true);
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('Friend request accepted.')));
                            }
                            if (mounted) setState(() => _processing.remove(item['id'] as String));
                          },
                          child: _processing.contains(item['id'])
                              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                              : const Text('Accept follow'),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          onPressed: _processing.contains(item['id'])
                              ? null
                              : () async {
                                  setState(() => _processing.add(item['id'] as String));
                                  await LeagueService.instance.respondFriendRequest(
                                      payload['requestId'] as String, false);
                                  if (mounted) setState(() => _processing.remove(item['id'] as String));
                                },
                          child: const Text('Decline'),
                        ),
                      ])
                    ],
                    if (isInvite) ...[
                      const SizedBox(height: 10),
                      FilledButton(
                        onPressed: _processing.contains(item['id'])
                            ? null
                            : () async {
                          setState(() => _processing.add(item['id'] as String));
                          final joinedLeague = await LeagueService.instance.respondLeagueInvite(
                              payload['inviteId'] as String, true);
                          if (context.mounted && joinedLeague != null) {
                            Navigator.of(context).push(MaterialPageRoute(
                                builder: (_) => LeagueLobbyPage(league: joinedLeague)));
                          }
                          if (mounted) setState(() => _processing.remove(item['id'] as String));
                        },
                        child: _processing.contains(item['id'])
                            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Text('Accept and join'),
                      ),
                      const SizedBox(width: 8),
                      TextButton(
                        onPressed: _processing.contains(item['id'])
                            ? null
                            : () async {
                                setState(() => _processing.add(item['id'] as String));
                                await LeagueService.instance.respondLeagueInvite(
                                    payload['inviteId'] as String, false);
                                if (mounted) setState(() => _processing.remove(item['id'] as String));
                              },
                        child: const Text('Decline'),
                      ),
                    ],
                  ]),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class _HomeHero extends StatelessWidget {
  const _HomeHero();

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 226,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(32),
        boxShadow: const [
          BoxShadow(
              color: Color(0x442c0a66), blurRadius: 24, offset: Offset(0, 12))
        ],
      ),
      child: Stack(
        children: [
          Positioned.fill(
            child:
                Image.asset('assets/puzzle_league_hero.png', fit: BoxFit.cover),
          ),
          if (AdService.isEmulator)
            Positioned(
              top: 10,
              right: 12,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                    color: Colors.black.withAlpha(190),
                    borderRadius: BorderRadius.circular(8)),
                child: Text(AdService.buildLabel,
                    style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.bold)),
              ),
            ),
          Positioned(
            right: 26,
            left: 125,
            bottom: 27,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                const Text('PUZZLE',
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: 27,
                        height: .9,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1.2,
                        shadows: [
                          Shadow(color: Color(0xff32158e), blurRadius: 4)
                        ])),
                const Text('LEAGUE',
                    style: TextStyle(
                        color: Color(0xffffe331),
                        fontSize: 30,
                        height: .95,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1.2,
                        shadows: [
                          Shadow(color: Color(0xff7e168f), blurRadius: 4)
                        ])),
                const SizedBox(height: 7),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                  decoration: BoxDecoration(
                      color: const Color(0xffed287b).withAlpha(225),
                      borderRadius: BorderRadius.circular(14)),
                  child: const Text('SLIDE  •  SOLVE  •  CELEBRATE!',
                      style: TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.w900)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ModeCard extends StatelessWidget {
  const _ModeCard(
      {required this.icon,
      required this.title,
      required this.description,
      required this.colors,
      required this.onTap});

  final IconData icon;
  final String title;
  final String description;
  final List<Color> colors;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 142,
        padding: const EdgeInsets.fromLTRB(18, 18, 16, 18),
        decoration: BoxDecoration(
          gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: colors),
          borderRadius: BorderRadius.circular(28),
          boxShadow: const [
            BoxShadow(
                color: Color(0x44371c70), blurRadius: 18, offset: Offset(0, 9))
          ],
        ),
        child: Row(
          children: [
            Container(
              width: 82,
              height: 98,
              decoration: BoxDecoration(
                  color: Colors.white.withAlpha(235),
                  borderRadius: BorderRadius.circular(24),
                  boxShadow: const [
                    BoxShadow(
                        color: Color(0x33000000),
                        blurRadius: 10,
                        offset: Offset(0, 5))
                  ]),
              child: Icon(icon, size: 52, color: const Color(0xff5423a9)),
            ),
            const SizedBox(width: 18),
            Expanded(
                child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(title,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 21,
                          fontWeight: FontWeight.w900)),
                  const SizedBox(height: 8),
                  Text(description,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          height: 1.25,
                          fontWeight: FontWeight.w600))
                ])),
            Container(
              width: 44,
              height: 44,
              decoration: const BoxDecoration(
                  color: Colors.white, shape: BoxShape.circle),
              child: const Icon(Icons.arrow_forward_rounded,
                  color: Color(0xff5925ba), size: 28),
            ),
          ],
        ),
      ),
    );
  }
}

class _BannerAdArea extends StatefulWidget {
  const _BannerAdArea();

  @override
  State<_BannerAdArea> createState() => _BannerAdAreaState();
}

class _BannerAdAreaState extends State<_BannerAdArea> {
  BannerAd? _banner;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    final banner = BannerAd(
      adUnitId: AdService.bannerAdUnitId,
      size: AdSize.banner,
      request: const AdRequest(),
      listener: BannerAdListener(
        onAdLoaded: (ad) {
          if (mounted) setState(() => _banner = ad as BannerAd);
        },
        onAdFailedToLoad: (ad, _) {
          ad.dispose();
          if (mounted) setState(() => _failed = true);
        },
      ),
    );
    banner.load();
  }

  @override
  void dispose() {
    _banner?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 52,
      alignment: Alignment.center,
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: _banner == null
          ? Text(_failed ? 'Ad unavailable' : 'Loading ad...')
          : AdWidget(ad: _banner!),
    );
  }
}

class LeagueSetupPage extends StatefulWidget {
  const LeagueSetupPage({super.key});

  @override
  State<LeagueSetupPage> createState() => _LeagueSetupPageState();
}

class _LeagueSetupPageState extends State<LeagueSetupPage> {
  bool _creating = true;
  static const _size = 3;
  static const _schedule = 'Standard: completion points';
  final _codeController = TextEditingController();
  bool _busy = false;
  String? _errorMessage;

  @override
  void dispose() {
    _codeController.dispose();
    super.dispose();
  }

  void _openLobby(LeagueInfo info) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => LeagueLobbyPage(league: info),
      ),
    );
  }

  void _showSetupError(String title, Object error) {
    final message = error.toString().replaceFirst('Exception: ', '');
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        icon: const Icon(Icons.error_outline_rounded,
            color: Color(0xffd72cf2), size: 36),
        title: Text(title),
        content: Text(message),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  Future<void> _createLeague() async {
    setState(() {
      _busy = true;
      _errorMessage = null;
    });
    try {
      final league = await LeagueService.instance
          .createLeague(gridSize: _size, pointsSchedule: _schedule);
      if (mounted) _openLobby(league);
    } catch (error) {
      if (mounted) {
        _showSetupError('Could not create league', error);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _joinLeague() async {
    final code = _codeController.text.trim();
    if (code.length != 6) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Enter a six-digit league code.')));
      return;
    }
    setState(() {
      _busy = true;
      _errorMessage = null;
    });
    try {
      final league = await LeagueService.instance.joinLeague(code);
      if (mounted) _openLobby(league);
    } catch (error) {
      if (mounted) {
        _showSetupError('Could not join league', error);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('League Competition')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(20, 22, 20, 20),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xff5b2ee6), Color(0xffd72cf2)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(28),
                boxShadow: const [
                  BoxShadow(color: Color(0x332d125f), blurRadius: 18, offset: Offset(0, 8))
                ],
              ),
              child: const Row(
                children: [
                  CircleAvatar(
                    radius: 28,
                    backgroundColor: Color(0x44ffffff),
                    child: Icon(Icons.groups_rounded, color: Colors.white, size: 32),
                  ),
                  SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Make some noise!', style: TextStyle(color: Colors.white, fontSize: 25, fontWeight: FontWeight.w900)),
                        SizedBox(height: 5),
                        Text('Create a room or join a friendâ€™s league.', style: TextStyle(color: Colors.white70)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            const SizedBox(height: 0),
            Text('Create a room or jump into a friend’s league.',
                style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant)),
            const SizedBox(height: 18),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(
                    value: true,
                    label: Text('Create league'),
                    icon: Icon(Icons.add)),
                ButtonSegment(
                    value: false,
                    label: Text('Join league'),
                    icon: Icon(Icons.login)),
              ],
              selected: {_creating},
              style: ButtonStyle(
                backgroundColor: WidgetStateProperty.resolveWith((states) =>
                    states.contains(WidgetState.selected)
                        ? const Color(0xffe4d8ff)
                        : Colors.white.withAlpha(150)),
                foregroundColor:
                    const WidgetStatePropertyAll(Color(0xff32135e)),
              ),
              onSelectionChanged: (value) =>
                  setState(() => _creating = value.first),
            ),
            const SizedBox(height: 24),
            const SizedBox(height: 18),
            if (_creating) ...[
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Color(0xffffd86f), Color(0xffff6bb5)],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(24),
                  boxShadow: const [
                    BoxShadow(
                        color: Color(0x22000000),
                        blurRadius: 14,
                        offset: Offset(0, 7))
                  ],
                ),
                child: Row(
                  children: [
                    CircleAvatar(
                      radius: 24,
                      backgroundColor: Color(0x66ffffff),
                      child: Icon(Icons.extension,
                          size: 31, color: Color(0xff4b176d)),
                    ),
                    SizedBox(width: 14),
                    Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                          Text('Classic 3 x 3',
                              style: TextStyle(
                                  fontSize: 20, fontWeight: FontWeight.bold)),
                          SizedBox(height: 4),
                          Text('Complete the puzzle and earn 10 points.')
                        ]))
                  ],
                ),
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: _busy ? null : _createLeague,
                style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xff5f3b95),
                    foregroundColor: Colors.white,
                    minimumSize: const Size.fromHeight(52),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18))),
                icon: _busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.add_circle_outline),
                label: Text(_busy ? 'Creating league...' : 'Create league'),
              ),
            ] else ...[
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                      colors: [Color(0xffd8f7ff), Color(0xffe6d5ff)]),
                  borderRadius: BorderRadius.circular(22),
                ),
                child: const Text('Enter your friend’s code and join the fun!',
                    style: TextStyle(
                        color: Color(0xff32135e),
                        fontWeight: FontWeight.w800,
                        fontSize: 16)),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _codeController,
                keyboardType: TextInputType.number,
                maxLength: 6,
                decoration: const InputDecoration(
                    labelText: 'Six-digit league code',
                    border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _busy ? null : _joinLeague,
                style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xffd82cf0),
                    foregroundColor: Colors.white,
                    minimumSize: const Size.fromHeight(52),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18))),
                icon: const Icon(Icons.login),
                label: Text(_busy ? 'Joining league...' : 'Join league'),
              ),
            ],
          ],
        ),
      ),
      bottomNavigationBar: const _BannerAdArea(),
    );
  }
}

class LeagueLobbyPage extends StatefulWidget {
  const LeagueLobbyPage({super.key, required this.league});

  final LeagueInfo league;

  @override
  State<LeagueLobbyPage> createState() => _LeagueLobbyPageState();
}

class _LeagueLobbyPageState extends State<LeagueLobbyPage> {
  bool _starting = false;
  bool _navigatedToGame = false;

  Future<void> _shareOnWhatsApp() async {
    final message =
        'Join my Puzzle League! Open the app and enter league code ${widget.league.code}.';
    final uri = Uri.parse('whatsapp://send').replace(
        queryParameters: <String, String>{'text': message});
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('WhatsApp is not installed.')));
      }
    }
  }

  Future<void> _openInviteDialog() async {
    final controller = TextEditingController();
    List<UserSearchResult> users = [];
    var searching = false;
    var searchVersion = 0;
    var dialogOpen = true;
    final sendingUsers = <String>{};
    final sentUsers = <String>{};
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Invite friends'),
          content: SizedBox(
            width: 360,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                controller: controller,
                autofocus: true,
                onChanged: (value) async {
                  final version = ++searchVersion;
                  final query = value.trim();
                  if (query.length < 2) {
                    if (!dialogOpen || !context.mounted) return;
                    setDialogState(() {
                      users = [];
                      searching = false;
                    });
                    return;
                  }
                  if (!dialogOpen || !context.mounted) return;
                  setDialogState(() => searching = true);
                  try {
                    final found = await LeagueService.instance.searchUsers(query);
                    if (!dialogOpen || !context.mounted || version != searchVersion) return;
                    setDialogState(() => users = found);
                  } finally {
                    if (dialogOpen && context.mounted && version == searchVersion) {
                      setDialogState(() => searching = false);
                    }
                  }
                },
                decoration: InputDecoration(
                    labelText: 'Search name or @handle',
                    suffixIcon: IconButton(
                        icon: const Icon(Icons.search),
                        onPressed: () async {
                          if (controller.text.trim().length < 2) return;
                          if (!dialogOpen || !context.mounted) return;
                          setDialogState(() => searching = true);
                          try {
                            users = await LeagueService.instance
                                .searchUsers(controller.text.trim());
                          } finally {
                            if (dialogOpen && context.mounted) {
                              setDialogState(() => searching = false);
                            }
                          }
                        })),
              ),
              const SizedBox(height: 12),
              if (searching) const CircularProgressIndicator(),
              for (final user in users)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(user.displayName),
                  subtitle: Text('@${user.handle}'),
                  trailing: TextButton(
                    onPressed: sendingUsers.contains(user.uid) ||
                            sentUsers.contains(user.uid)
                        ? null
                        : () async {
                            if (!dialogOpen || !context.mounted) return;
                            setDialogState(() => sendingUsers.add(user.uid));
                            try {
                              try {
                                await LeagueService.instance.sendLeagueInvite(
                                    widget.league.id, user.uid);
                                if (dialogOpen && context.mounted) {
                                  setDialogState(() => sentUsers.add(user.uid));
                                  ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                          content: Text('League invitation sent.')));
                                }
                              } catch (_) {
                                await LeagueService.instance
                                    .sendFriendRequest(user.uid);
                                if (dialogOpen && context.mounted) {
                                  setDialogState(() => sentUsers.add(user.uid));
                                  ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                          content: Text('Friend request sent. Accept it before sending a league invite.')));
                                }
                              }
                            } catch (error) {
                              if (dialogOpen && context.mounted) {
                                ScaffoldMessenger.of(context)
                                    .showSnackBar(SnackBar(content: Text('$error')));
                              }
                            } finally {
                              if (context.mounted) {
                                setDialogState(() => sendingUsers.remove(user.uid));
                              }
                            }
                          },
                    child: sendingUsers.contains(user.uid)
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : Text(sentUsers.contains(user.uid) ? 'Sent ✓' : 'Invite'),
                  ),
                ),
              if (!searching && controller.text.trim().length >= 2 && users.isEmpty)
                const Padding(
                    padding: EdgeInsets.all(12), child: Text('No users found')),
            ]),
          ),
          actions: [
            TextButton(
                onPressed: () {
                  dialogOpen = false;
                  searchVersion++;
                  Navigator.pop(dialogContext);
                },
                child: const Text('Close'))
          ],
        ),
      ),
    );
    dialogOpen = false;
    searchVersion++;
    Future<void>.delayed(const Duration(milliseconds: 500), controller.dispose);
  }

  Future<void> _start() async {
    setState(() => _starting = true);
    try {
      await LeagueService.instance.startLeague(widget.league);
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Competition start scheduled.')));
    } catch (error) {
      if (mounted) {
        setState(() => _starting = false);
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Could not start league: $error')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('League lobby')),
      body: SafeArea(
        child: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
          stream: LeagueService.instance.league(widget.league.id),
          builder: (context, leagueSnapshot) {
            final status = leagueSnapshot.data?.data()?['status'] as String?;
            if (status == 'starting') {
              final scheduled =
                  leagueSnapshot.data?.data()?['scheduledStartAt'];
              final startAt = scheduled is Timestamp
                  ? scheduled.toDate()
                  : DateTime.now().add(const Duration(seconds: 5));
              if (!_navigatedToGame) {
                _navigatedToGame = true;
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (!mounted) return;
                  Navigator.pushReplacement(
                    context,
                    MaterialPageRoute(
                        builder: (_) => LeagueGamePage(
                            league: widget.league, startAt: startAt)),
                  );
                });
              }
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.flag_circle,
                          size: 72, color: Colors.deepPurple),
                      const SizedBox(height: 16),
                      Text('Competition starting',
                          style: Theme.of(context).textTheme.headlineSmall),
                      const SizedBox(height: 8),
                      const Text(
                          'The server has locked the league. Loading the shared puzzle...'),
                      const SizedBox(height: 20),
                      const CircularProgressIndicator(),
                    ],
                  ),
                ),
              );
            }
            return ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Container(
                  padding: const EdgeInsets.all(22),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xff5b2ee6), Color(0xffe12cf0)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(28),
                    boxShadow: const [
                      BoxShadow(
                          color: Color(0x33000000),
                          blurRadius: 18,
                          offset: Offset(0, 8))
                    ],
                  ),
                  child: Column(
                    children: [
                      const Icon(Icons.celebration_rounded,
                          size: 36, color: Colors.white),
                      const SizedBox(height: 6),
                      Text('Invite your crew',
                          style: const TextStyle(
                              color: Colors.white,
                              fontSize: 17,
                              fontWeight: FontWeight.w800)),
                      const SizedBox(height: 2),
                      Text('Share this league code',
                          style: const TextStyle(color: Colors.white70)),
                      const SizedBox(height: 4),
                      Text(widget.league.code,
                          style: const TextStyle(
                              color: Colors.white,
                              fontSize: 40,
                              letterSpacing: 8,
                              fontWeight: FontWeight.w900)),
                      const SizedBox(height: 10),
                      OutlinedButton.icon(
                        onPressed: _shareOnWhatsApp,
                        icon: const Icon(Icons.chat_rounded),
                        label: const Text('Invite on WhatsApp'),
                        style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            side: const BorderSide(color: Colors.white70)),
                      ),
                      const SizedBox(height: 6),
                      OutlinedButton.icon(
                        onPressed: _openInviteDialog,
                        icon: const Icon(Icons.person_add_alt_1_rounded),
                        label: const Text('Invite in the app'),
                        style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            side: const BorderSide(color: Colors.white70)),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                        colors: [Color(0xffffd86f), Color(0xffff8db7)]),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    children: [
                      const CircleAvatar(
                          backgroundColor: Color(0x66ffffff),
                          child: Icon(Icons.grid_3x3,
                              color: Color(0xff4b176d))),
                      const SizedBox(width: 12),
                      const Expanded(
                          child: Text('Classic puzzle',
                              style: TextStyle(
                                  color: Color(0xff35145f),
                                  fontWeight: FontWeight.w800,
                                  fontSize: 16))),
                      Text('${widget.league.gridSize} × ${widget.league.gridSize}',
                          style: const TextStyle(
                              color: Color(0xff35145f),
                              fontWeight: FontWeight.w900)),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                        colors: [Color(0xffd8f7ff), Color(0xffe6d5ff)]),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    children: [
                      const CircleAvatar(
                          backgroundColor: Color(0x66ffffff),
                          child: Icon(Icons.stars_rounded,
                              color: Color(0xff5b2ee6))),
                      const SizedBox(width: 12),
                      Expanded(
                          child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Points schedule',
                              style: TextStyle(
                                  color: Color(0xff35145f),
                                  fontWeight: FontWeight.w800,
                                  fontSize: 16)),
                          Text(widget.league.pointsSchedule,
                              style: const TextStyle(
                                  color: Color(0xff6d5a82))),
                        ],
                      )),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                const Align(
                    alignment: Alignment.centerLeft,
                    child: Text('Players in this league',
                        style: TextStyle(
                            color: Color(0xff32135e),
                            fontSize: 18,
                            fontWeight: FontWeight.w900))),
                const SizedBox(height: 8),
                StreamBuilder<List<LeaguePlayer>>(
                  stream: LeagueService.instance.players(widget.league.id),
                  builder: (context, snapshot) {
                    if (snapshot.hasError)
                      return Text('Could not load players: ${snapshot.error}');
                    if (!snapshot.hasData)
                      return const Center(child: CircularProgressIndicator());
                    final players = snapshot.data!;
                    return Column(
                      children: [
                        for (final player in players)
                          Container(
                            margin: const EdgeInsets.only(bottom: 8),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 10),
                            decoration: BoxDecoration(
                              color: Colors.white.withAlpha(180),
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: Row(
                              children: [
                                const CircleAvatar(
                                    backgroundColor: Color(0xff7355a2),
                                    child: Icon(Icons.person,
                                        color: Colors.white)),
                                const SizedBox(width: 12),
                                Expanded(
                                    child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(player.name,
                                        style: const TextStyle(
                                            color: Color(0xff32135e),
                                            fontWeight: FontWeight.w800)),
                                    if (player.handle.isNotEmpty)
                                      Text('@${player.handle}',
                                          style: const TextStyle(
                                              color: Color(0xff7355a2),
                                              fontSize: 12)),
                                  ],
                                )),
                                Text(player.ready ? 'Ready' : 'Joined',
                                    style: const TextStyle(
                                        color: Color(0xff7355a2),
                                        fontWeight: FontWeight.w700)),
                              ],
                            ),
                          ),
                        if (players.length == 1)
                          Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                                color: const Color(0xffffe8f4),
                                borderRadius: BorderRadius.circular(16)),
                            child: const Row(
                              children: [
                                Icon(Icons.hourglass_empty,
                                    color: Color(0xffd72cf2)),
                                SizedBox(width: 12),
                                Text('Waiting for other players',
                                    style: TextStyle(
                                        color: Color(0xff6d3b80),
                                        fontWeight: FontWeight.w700)),
                              ],
                            ),
                          ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: widget.league.isHost && !_starting ? _start : null,
                  style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xff5f3b95),
                      foregroundColor: Colors.white,
                      minimumSize: const Size.fromHeight(54),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18))),
                  icon: const Icon(Icons.play_arrow),
                  label: Text(_starting
                      ? 'Starting competition...'
                      : 'Start competition'),
                ),
              ],
            );
          },
        ),
      ),
      bottomNavigationBar: const _BannerAdArea(),
    );
  }
}

class LeagueCountdownPage extends StatefulWidget {
  const LeagueCountdownPage(
      {super.key, required this.league, required this.startAt});

  final LeagueInfo league;
  final DateTime startAt;

  @override
  State<LeagueCountdownPage> createState() => _LeagueCountdownPageState();
}

class _LeagueCountdownPageState extends State<LeagueCountdownPage> {
  Timer? _timer;
  int _seconds = 0;
  late DateTime _clientStartAt;
  String? _preloadedImageUrl;

  @override
  void initState() {
    super.initState();
    // Start downloading the shared league image during the countdown so the
    // board can render immediately when the match begins.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_preloadPuzzleImage());
    });
    final maximumWait = DateTime.now().add(const Duration(seconds: 5));
    _clientStartAt =
        widget.startAt.isBefore(maximumWait) ? widget.startAt : maximumWait;
    _tick();
    _timer = Timer.periodic(const Duration(milliseconds: 250), (_) => _tick());
  }

  Future<void> _preloadPuzzleImage() async {
    final storagePath = widget.league.storagePath;
    if (storagePath == null || storagePath.isEmpty || !mounted) return;
    try {
      final url =
          await PuzzleLibraryService.instance.downloadUrlFor(storagePath);
      if (url != null && mounted) {
        _preloadedImageUrl = url;
        await precacheImage(NetworkImage(url), context);
      }
    } catch (_) {
      // The game page will use its normal fallback if preloading fails.
    }
  }

  void _tick() {
    final remaining = _clientStartAt.difference(DateTime.now()).inMilliseconds;
    if (remaining <= 0) {
      _timer?.cancel();
      if (mounted) {
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
              builder: (_) => LeagueGamePage(
                  league: widget.league,
                  preloadedImageUrl: _preloadedImageUrl)),
        );
      }
      return;
    }
    if (mounted) setState(() => _seconds = (remaining / 1000).ceil());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Get ready')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 24),
          child: Column(
            children: [
              Container(
                height: 190,
                width: double.infinity,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(28),
                  boxShadow: const [
                    BoxShadow(
                        color: Color(0x332c0a66),
                        blurRadius: 18,
                        offset: Offset(0, 9))
                  ],
                ),
                child: _preloadedImageUrl == null
                    ? const ColoredBox(color: Color(0xffe9dcf6))
                    : Image.network(
                        _preloadedImageUrl!,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) =>
                            const ColoredBox(color: Color(0xffe9dcf6)),
                      ),
              ),
              const SizedBox(height: 18),
              Container(
                margin: const EdgeInsets.all(24),
                padding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 42),
                decoration: BoxDecoration(
                  gradient: LinearGradient(colors: [
                    Theme.of(context).colorScheme.primary,
                    Theme.of(context).colorScheme.tertiary
                  ]),
                  borderRadius: BorderRadius.circular(34),
                  boxShadow: const [
                    BoxShadow(
                        color: Color(0x44000000),
                        blurRadius: 24,
                        offset: Offset(0, 12))
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.rocket_launch_rounded,
                        size: 58,
                        color: Theme.of(context).colorScheme.onPrimary),
                    const SizedBox(height: 14),
                    Text('Get ready!',
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.onPrimary,
                            fontSize: 28,
                            fontWeight: FontWeight.w900)),
                    const SizedBox(height: 4),
                    Text('Everyone starts together',
                        style: TextStyle(
                            color: Theme.of(context)
                                .colorScheme
                                .onPrimary
                                .withAlpha(220))),
                    const SizedBox(height: 18),
                    Text('$_seconds',
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.onPrimary,
                            fontSize: 86,
                            height: .95,
                            fontWeight: FontWeight.w900)),
                    const SizedBox(height: 12),
                    Text(
                        '${widget.league.gridSize} × ${widget.league.gridSize} puzzle',
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.onPrimary,
                            fontSize: 16,
                            fontWeight: FontWeight.w700)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: const _BannerAdArea(),
    );
  }
}

class LeagueGamePage extends StatefulWidget {
  const LeagueGamePage(
      {super.key, required this.league, this.startAt, this.preloadedImageUrl});

  final LeagueInfo league;
  final DateTime? startAt;
  final String? preloadedImageUrl;

  @override
  State<LeagueGamePage> createState() => _LeagueGamePageState();
}

class _LeagueGamePageState extends State<LeagueGamePage> {
  final _random = Random();
  Timer? _timer;
  Timer? _countdownTimer;
  Timer? _progressTimer;
  StreamSubscription<List<LeagueResult>>? _resultSubscription;
  late List<int> _tiles;
  int _moves = 0;
  int _seconds = 0;
  bool _complete = false;
  bool _completionFlowStarted = false;
  String? _completionMessage;
  bool _started = false;
  bool _countdownStarted = false;
  int _countdownSeconds = 5;
  late DateTime _clientStartAt;
  String? _puzzleImageUrl;
  bool _puzzleImageFailed = false;

  @override
  void initState() {
    super.initState();
    NotificationService.gameScreenActive.value = true;
    if (widget.preloadedImageUrl != null) {
      _puzzleImageUrl = widget.preloadedImageUrl;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _startCountdown();
      });
    } else {
      _loadPublishedPuzzleImage();
    }
    _resultSubscription =
        LeagueService.instance.results(widget.league.id).listen((results) {
      final currentUserId = FirebaseAuth.instance.currentUser?.uid;
      final anotherPlayerFinished =
          results.any((result) => result.completed && result.id != currentUserId);
      if (!anotherPlayerFinished || _complete || !mounted) return;
      _saveProgress();
      _showCompletionFlow('Another player completed the puzzle.');
    });
    final total = widget.league.gridSize * widget.league.gridSize;
    _tiles = List<int>.generate(
        total, (index) => index == total - 1 ? 0 : index + 1);
    var blank = total - 1;
    for (var i = 0; i < total * 80; i++) {
      final row = blank ~/ widget.league.gridSize;
      final col = blank % widget.league.gridSize;
      final choices = <int>[
        if (row > 0) blank - widget.league.gridSize,
        if (row < widget.league.gridSize - 1) blank + widget.league.gridSize,
        if (col > 0) blank - 1,
        if (col < widget.league.gridSize - 1) blank + 1,
      ];
      final next = choices[_random.nextInt(choices.length)];
      _tiles[blank] = _tiles[next];
      _tiles[next] = 0;
      blank = next;
    }
  }

  void _startCountdown() {
    if (_countdownStarted || _started || !mounted) return;
    _countdownStarted = true;
    _clientStartAt = DateTime.now().add(const Duration(seconds: 5));
    setState(() => _countdownSeconds = 5);
    _tickCountdown();
    _countdownTimer = Timer.periodic(
        const Duration(milliseconds: 250), (_) => _tickCountdown());
  }

  void _tickCountdown() {
    final remaining = _clientStartAt.difference(DateTime.now()).inMilliseconds;
    if (remaining <= 0) {
      _countdownTimer?.cancel();
      _beginGame();
      return;
    }
    if (mounted) {
      setState(() => _countdownSeconds = (remaining / 1000).ceil());
    }
  }

  void _beginGame() {
    if (_started) return;
    if (mounted) setState(() => _started = true);
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && !_complete) setState(() => _seconds++);
    });
  }

  Future<void> _loadPublishedPuzzleImage() async {
    try {
      final url = await PuzzleLibraryService.instance
          .downloadUrlFor(widget.league.storagePath);
      if (url == null) throw StateError('No shared puzzle image was selected.');
      if (!mounted) return;
      await precacheImage(NetworkImage(url), context);
      if (!mounted) return;
      setState(() => _puzzleImageUrl = url);
      _startCountdown();
    } catch (_) {
      if (mounted) setState(() => _puzzleImageFailed = true);
    }
  }

  List<int> _neighbors(int index) {
    final row = index ~/ widget.league.gridSize;
    final col = index % widget.league.gridSize;
    return <int>[
      if (row > 0) index - widget.league.gridSize,
      if (row < widget.league.gridSize - 1) index + widget.league.gridSize,
      if (col > 0) index - 1,
      if (col < widget.league.gridSize - 1) index + 1,
    ];
  }

  void _move(int index) {
    if (_complete) return;
    final blank = _tiles.indexOf(0);
    if (!_neighbors(blank).contains(index)) return;
    setState(() {
      _tiles[blank] = _tiles[index];
      _tiles[index] = 0;
      _moves++;
      _queueProgressSave();
      _complete = _tiles.asMap().entries.every((entry) =>
          entry.value == (entry.key == _tiles.length - 1 ? 0 : entry.key + 1));
      if (_complete) {
        _timer?.cancel();
        _submitResult();
        Future<void>.microtask(() => _showCompletionFlow('Puzzle completed!'));
      }
    });
  }

  void _swipeMove(Offset delta) {
    if (!_started || _complete || delta.distance < 18) return;
    final blank = _tiles.indexOf(0);
    final row = blank ~/ widget.league.gridSize;
    final col = blank % widget.league.gridSize;
    int? source;
    if (delta.dx.abs() > delta.dy.abs()) {
      if (delta.dx > 0 && col > 0) source = blank - 1;
      if (delta.dx < 0 && col < widget.league.gridSize - 1) source = blank + 1;
    } else {
      if (delta.dy > 0 && row > 0) source = blank - widget.league.gridSize;
      if (delta.dy < 0 && row < widget.league.gridSize - 1) {
        source = blank + widget.league.gridSize;
      }
    }
    if (source != null) _move(source);
  }

  void _forceCompleteForDevelopment() {
    if (kReleaseMode || _complete) return;
    setState(() {
      _moves = max(_moves, 1);
      _complete = true;
      _timer?.cancel();
    });
    _submitResult();
    _showCompletionFlow('Puzzle completed!');
  }

  void _showCompletionFlow(String message) {
    if (_completionFlowStarted || !mounted) return;
    _completionFlowStarted = true;
    _timer?.cancel();
    setState(() {
      _complete = true;
      _completionMessage = message;
    });
    Future<void>.delayed(const Duration(seconds: 1), () {
      if (!mounted) return;
      AdService.showInterstitial(onComplete: _openLeaderboard);
    });
  }

  void _openLeaderboard() {
    if (!mounted) return;
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
          builder: (_) => LeagueLeaderboardPage(league: widget.league)),
    );
  }

  void _reshuffle() {
    if (_complete) return;
    final total = widget.league.gridSize * widget.league.gridSize;
    final reshuffled = List<int>.generate(
        total, (index) => index == total - 1 ? 0 : index + 1);
    var blank = total - 1;
    for (var i = 0; i < total * 80; i++) {
      final row = blank ~/ widget.league.gridSize;
      final col = blank % widget.league.gridSize;
      final choices = <int>[
        if (row > 0) blank - widget.league.gridSize,
        if (row < widget.league.gridSize - 1) blank + widget.league.gridSize,
        if (col > 0) blank - 1,
        if (col < widget.league.gridSize - 1) blank + 1,
      ];
      final next = choices[_random.nextInt(choices.length)];
      reshuffled[blank] = reshuffled[next];
      reshuffled[next] = 0;
      blank = next;
    }
    setState(() => _tiles = reshuffled);
  }

  void _showPuzzleImage() {
    showDialog<void>(
      context: context,
      builder: (_) => Dialog(
        child: InteractiveViewer(
          child: _puzzleImageUrl == null
              ? const Padding(
                  padding: EdgeInsets.all(32),
                  child: Text('Shared image is loading...'))
              : Image.network(_puzzleImageUrl!, fit: BoxFit.contain),
        ),
      ),
    );
  }

  Future<void> _submitResult() async {
    try {
      await LeagueService.instance.submitLeagueResult(
        league: widget.league,
        timeMs: _seconds * 1000,
        moves: _moves,
      );
    } catch (_) {
      // The result screen remains available if the connection is interrupted.
    }
  }

  void _queueProgressSave() {
    _progressTimer?.cancel();
    _progressTimer = Timer(const Duration(milliseconds: 500), _saveProgress);
  }

  Future<void> _saveProgress() async {
    if (_complete && _completionFlowStarted) return;
    try {
      await LeagueService.instance.submitLeagueProgress(
        league: widget.league,
        timeMs: _seconds * 1000,
        moves: _moves,
      );
    } catch (_) {
      // The next move or completion attempt will retry the progress update.
    }
  }

  @override
  void dispose() {
    NotificationService.gameScreenActive.value = false;
    _timer?.cancel();
    _countdownTimer?.cancel();
    _progressTimer?.cancel();
    _resultSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('League puzzle')),
      body: SafeArea(
        child: _complete
            ? _result()
            : Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                    child: Row(
                      children: [
                        Expanded(
                            child: _GameStat(
                                label: 'TIME',
                                value: '${_seconds}s',
                                icon: Icons.timer_outlined)),
                        const SizedBox(width: 10),
                        Expanded(
                            child: _GameStat(
                                label: 'MOVES',
                                value: '$_moves',
                                icon: Icons.touch_app_outlined)),
                      ],
                    ),
                  ),
                  Expanded(child: _board()),
                  if (_started) ...[
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        TextButton.icon(
                            onPressed: _showPuzzleImage,
                            icon: const Icon(Icons.visibility_outlined),
                            label: const Text('View image')),
                        TextButton.icon(
                            onPressed: _reshuffle,
                            icon: const Icon(Icons.shuffle),
                            label: const Text('Reshuffle')),
                      ],
                    ),
                    if (!kReleaseMode)
                      TextButton.icon(
                        onPressed: _forceCompleteForDevelopment,
                        icon: const Icon(Icons.bug_report_outlined),
                        label: const Text('Force complete (development)'),
                      ),
                  ],
                  const SizedBox(height: 12),
                ],
              ),
      ),
      bottomNavigationBar: const _BannerAdArea(),
    );
  }

  Widget _result() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.emoji_events, size: 72, color: Colors.amber),
          const SizedBox(height: 12),
          Text(_completionMessage ?? 'Completed!',
              style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold)),
          Text('Time $_seconds s    Moves $_moves'),
          const SizedBox(height: 16),
          const Text('Your result was submitted to the league.'),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => LeagueLeaderboardPage(league: widget.league)),
            ),
            icon: const Icon(Icons.leaderboard),
            label: const Text('View live leaderboard'),
          ),
        ],
      ),
    );
  }

  Widget _board() {
    final size = widget.league.gridSize;
    if (!_started) return _countdownImage();
    if (widget.league.storagePath != null &&
        _puzzleImageUrl == null &&
        !_puzzleImageFailed) {
      return const Center(child: CircularProgressIndicator());
    }
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 6),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(28),
        boxShadow: const [
          BoxShadow(
              color: Color(0x22000000), blurRadius: 18, offset: Offset(0, 8))
        ],
      ),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanEnd: (details) => _swipeMove(details.velocity.pixelsPerSecond),
        child: GridView.builder(
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate:
              SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: size),
          itemCount: _tiles.length,
          itemBuilder: (context, index) {
          final tile = _tiles[index];
          if (tile == 0) return const SizedBox.shrink();
          final tileRow = (tile - 1) ~/ size;
          final tileCol = (tile - 1) % size;
          return InkWell(
            onTap: () => _move(index),
            child: Container(
              margin: const EdgeInsets.all(2),
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(6)),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final board = constraints.maxWidth * size;
                  final cell = constraints.maxWidth;
                  return ClipRect(
                    child: SizedBox(
                      width: cell,
                      height: cell,
                      child: OverflowBox(
                        alignment: Alignment.topLeft,
                        maxWidth: board,
                        maxHeight: board,
                        child: Transform.translate(
                          offset: Offset(-tileCol * cell, -tileRow * cell),
                          child: _puzzleImageUrl == null
                              ? const ColoredBox(color: Color(0xffe9dcf6))
                              : Image.network(
                                  _puzzleImageUrl!,
                                  width: board,
                                  height: board,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) =>
                                      const ColoredBox(
                                          color: Color(0xffe9dcf6)),
                                ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          );
          },
        ),
      ),
    );
  }

  Widget _countdownImage() {
    final imageReady = _puzzleImageUrl != null;

    return Center(
      child: AspectRatio(
        aspectRatio: 1,
        child: Container(
          margin: const EdgeInsets.all(12),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(28),
            boxShadow: const [
              BoxShadow(
                  color: Color(0x33000000), blurRadius: 18, offset: Offset(0, 8))
            ],
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              imageReady
                  ? Image.network(_puzzleImageUrl!, fit: BoxFit.cover)
                  : Container(
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            Color(0xffd9edff),
                            Color(0xffeadcff),
                            Color(0xffffe3f1),
                          ],
                        ),
                      ),
                      alignment: Alignment.center,
                      child: Container(
                        margin: const EdgeInsets.all(28),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 22, vertical: 24),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: .86),
                          borderRadius: BorderRadius.circular(24),
                        ),
                        child: const Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.cloud_download_rounded,
                                color: Color(0xff5a3181), size: 42),
                            SizedBox(height: 12),
                            Text('Please wait',
                                style: TextStyle(
                                    color: Color(0xff35145f),
                                    fontSize: 21,
                                    fontWeight: FontWeight.w900)),
                            SizedBox(height: 6),
                            Text('Loading shared puzzle image...',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                    color: Color(0xff6d5a82),
                                    fontWeight: FontWeight.w600)),
                            SizedBox(height: 16),
                            SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(
                                  strokeWidth: 3, color: Color(0xff8b42d9)),
                            ),
                          ],
                        ),
                      ),
                    ),
              if (imageReady && _countdownStarted) ...[
                Container(color: const Color(0x660f0924)),
                Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 34, vertical: 20),
                    decoration: BoxDecoration(
                      color: const Color(0xdd4f2b72),
                      borderRadius: BorderRadius.circular(26),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('Get ready!',
                            style: TextStyle(
                                color: Colors.white,
                                fontSize: 24,
                                fontWeight: FontWeight.w900)),
                        const SizedBox(height: 4),
                        const Text('Everyone starts together',
                            style: TextStyle(color: Colors.white70)),
                        const SizedBox(height: 4),
                        Text('$_countdownSeconds',
                            style: const TextStyle(
                                color: Colors.white,
                                fontSize: 78,
                                height: .95,
                                fontWeight: FontWeight.w900)),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class LeagueLeaderboardPage extends StatelessWidget {
  const LeagueLeaderboardPage({super.key, required this.league});

  final LeagueInfo league;

  String _time(int milliseconds) {
    final seconds = milliseconds ~/ 1000;
    return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Competition dashboard')),
      body: StreamBuilder<List<LeaguePlayer>>(
        stream: LeagueService.instance.players(league.id),
        builder: (context, playersSnapshot) {
          if (playersSnapshot.hasError)
            return Center(
                child: Text(
                    'Could not load participants: ${playersSnapshot.error}'));
          return StreamBuilder<List<LeagueResult>>(
            stream: LeagueService.instance.results(league.id),
            builder: (context, resultsSnapshot) {
              if (!resultsSnapshot.hasData || !playersSnapshot.hasData)
                return const Center(child: CircularProgressIndicator());
              final players = playersSnapshot.data!;
              final results = resultsSnapshot.data!;
              final resultById = {
                for (final result in results) result.id: result
              };
              final orderedPlayers = [...players]..sort((a, b) {
                  final ar = resultById[a.id];
                  final br = resultById[b.id];
                  if (ar == null && br == null) return a.name.compareTo(b.name);
                  if (ar == null) return 1;
                  if (br == null) return -1;
                  return ar.timeMs == br.timeMs
                      ? ar.moves.compareTo(br.moves)
                      : ar.timeMs.compareTo(br.timeMs);
                });
              final completedCount = results.where((result) => result.completed).length;
              return ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                children: [
                  Container(
                    padding: const EdgeInsets.fromLTRB(22, 22, 22, 18),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [Color(0xff30106b), Color(0xff8f25f5), Color(0xffd52cff)]),
                      borderRadius: BorderRadius.circular(30),
                      boxShadow: const [
                        BoxShadow(
                            color: Color(0x33000000),
                            blurRadius: 18,
                            offset: Offset(0, 8))
                      ],
                    ),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(children: [
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                  color: Colors.white.withAlpha(35),
                                  borderRadius: BorderRadius.circular(15)),
                              child: const Icon(Icons.emoji_events_rounded,
                                  color: Colors.white, size: 26),
                            ),
                            const SizedBox(width: 12),
                            const Expanded(child: Text('LEAGUE RESULTS',
                                style: TextStyle(color: Colors.white70,
                                    fontSize: 12, fontWeight: FontWeight.w800,
                                    letterSpacing: 1.2))),
                            Text('$completedCount/${players.length}',
                                style: const TextStyle(color: Colors.white,
                                    fontSize: 16, fontWeight: FontWeight.w800)),
                          ]),
                          const SizedBox(height: 16),
                          const SizedBox(height: 6),
                          Text('Leaderboard',
                              style: TextStyle(
                                  color: scheme.onPrimary,
                                  fontSize: 30,
                                  fontWeight: FontWeight.bold)),
                          const SizedBox(height: 4),
                          Text('Fastest time wins • moves break ties',
                              style: TextStyle(
                                  color: scheme.onPrimary.withAlpha(220))),
                          const SizedBox(height: 14),
                          Row(children: [
                            _LeaderboardChip(icon: Icons.people_alt_rounded,
                                text: '${players.length} players'),
                            const SizedBox(width: 8),
                            _LeaderboardChip(icon: Icons.check_circle_rounded,
                                text: '$completedCount completed'),
                          ]),
                        ]),
                  ),
                  const SizedBox(height: 18),
                  ...orderedPlayers.asMap().entries.map((entry) {
                    final index = entry.key;
                    final player = entry.value;
                    final result = resultById[player.id];
                    final rank = result == null ? null : index + 1;
                    final medalColor = index == 0
                        ? Colors.amber
                        : index == 1
                            ? Colors.blueGrey
                            : index == 2
                                ? Colors.deepOrange
                                : scheme.primaryContainer;
                    return Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
                      decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(22),
                          border: Border.all(
                              color: index == 0 ? const Color(0xffffc107) : const Color(0xffeadff5),
                              width: index == 0 ? 1.5 : 1),
                          boxShadow: const [
                            BoxShadow(color: Color(0x12000000), blurRadius: 10,
                                offset: Offset(0, 4))
                          ]),
                      child: Row(children: [
                        CircleAvatar(
                            backgroundColor: medalColor,
                            child: Text(rank?.toString() ?? '–',
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold))),
                        const SizedBox(width: 12),
                        Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                              Text(player.name,
                                  style: const TextStyle(
                                      color: const Color(0xff241044),
                                      fontWeight: FontWeight.w900,
                                      fontSize: 16)),
                              if (player.handle.isNotEmpty)
                                Text('@${player.handle}',
                                    style: TextStyle(
                                        color: scheme.onSurfaceVariant,
                                        fontSize: 12)),
                              const SizedBox(height: 4),
                              Text(result == null
                                  ? 'Playing / waiting'
                                  : '${_time(result.timeMs)}  •  ${result.moves} moves')
                            ])),
                        result == null
                            ? const Icon(Icons.hourglass_empty)
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                    Text('+${result.points}',
                                        style: TextStyle(
                                            color: scheme.primary,
                                            fontWeight: FontWeight.bold)),
                                    const Text('points')
                                  ]),
                      ]),
                    );
                  }),
                ],
              );
            },
          );
        },
      ),
      bottomNavigationBar: const _BannerAdArea(),
    );
  }
}

class _LeaderboardChip extends StatelessWidget {
  const _LeaderboardChip({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: Colors.white.withAlpha(35),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, color: Colors.white, size: 15),
        const SizedBox(width: 5),
        Text(text, style: const TextStyle(color: Colors.white,
            fontSize: 11, fontWeight: FontWeight.w700)),
      ]),
    );
  }
}

class _GameStat extends StatelessWidget {
  const _GameStat(
      {required this.label, required this.value, required this.icon});

  final String label;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(18),
        boxShadow: const [
          BoxShadow(
              color: Color(0x18000000), blurRadius: 10, offset: Offset(0, 4))
        ],
      ),
      child: Row(
        children: [
          Icon(icon, size: 20, color: scheme.primary),
          const SizedBox(width: 8),
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label,
                style: TextStyle(
                    fontSize: 10,
                    letterSpacing: 1.2,
                    color: scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w700)),
            Text(value,
                style:
                    const TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
          ]),
        ],
      ),
    );
  }
}

class PuzzleHomePage extends StatefulWidget {
  const PuzzleHomePage({super.key});

  @override
  State<PuzzleHomePage> createState() => _PuzzleHomePageState();
}

class _PuzzleHomePageState extends State<PuzzleHomePage> {
  final _picker = ImagePicker();
  final _random = Random();
  XFile? _image;
  Uint8List? _imageBytes;
  static const _size = 3;
  List<int> _tiles = <int>[];
  int _moves = 0;
  int _seconds = 0;
  Timer? _timer;
  bool _playing = false;
  bool _complete = false;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _selectImage() async {
    final picked = await _picker.pickImage(source: ImageSource.gallery);
    if (picked == null || !mounted) return;
    final bytes = await picked.readAsBytes();
    if (!mounted) return;
    setState(() {
      _image = picked;
      _imageBytes = bytes;
    });
  }

  void _showOriginalPreview() {
    if (_imageBytes == null) return;
    showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        child: InteractiveViewer(
          child: Image.memory(_imageBytes!, fit: BoxFit.contain),
        ),
      ),
    );
  }

  void _startGame() {
    if (_imageBytes == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Choose an image before starting the puzzle.')),
      );
      return;
    }
    _timer?.cancel();
    final total = _size * _size;
    _tiles = List<int>.generate(
      total,
      (index) => index == total - 1 ? 0 : index + 1,
    );
    var blank = total - 1;
    for (var i = 0; i < total * 80; i++) {
      final neighbors = _neighbors(blank);
      final next = neighbors[_random.nextInt(neighbors.length)];
      _tiles[blank] = _tiles[next];
      _tiles[next] = 0;
      blank = next;
    }
    if (_isSolved()) return _startGame();
    setState(() {
      _moves = 0;
      _seconds = 0;
      _playing = true;
      _complete = false;
    });
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _seconds++);
    });
  }

  List<int> _neighbors(int index) {
    final row = index ~/ _size;
    final col = index % _size;
    return <int>[
      if (row > 0) index - _size,
      if (row < _size - 1) index + _size,
      if (col > 0) index - 1,
      if (col < _size - 1) index + 1,
    ];
  }

  void _move(int index) {
    if (!_playing || _complete) return;
    final blank = _tiles.indexOf(0);
    if (!_neighbors(blank).contains(index)) return;
    setState(() {
      _tiles[blank] = _tiles[index];
      _tiles[index] = 0;
      _moves++;
      _complete = _isSolved();
      if (_complete) {
        _playing = false;
        _timer?.cancel();
        Future<void>.delayed(
            const Duration(milliseconds: 700), AdService.showInterstitial);
      }
    });
  }

  void _swipeMove(Offset delta) {
    if (!_playing || _complete || delta.distance < 18) return;
    final blank = _tiles.indexOf(0);
    final row = blank ~/ _size;
    final col = blank % _size;
    int? source;
    if (delta.dx.abs() > delta.dy.abs()) {
      if (delta.dx > 0 && col > 0) source = blank - 1;
      if (delta.dx < 0 && col < _size - 1) source = blank + 1;
    } else {
      if (delta.dy > 0 && row > 0) source = blank - _size;
      if (delta.dy < 0 && row < _size - 1) source = blank + _size;
    }
    if (source != null) _move(source);
  }

  void _forceCompleteForDevelopment() {
    if (kReleaseMode || !_playing || _complete) return;
    setState(() {
      _moves = max(_moves, 1);
      _complete = true;
      _playing = false;
      _timer?.cancel();
    });
    Future<void>.delayed(
        const Duration(milliseconds: 700), AdService.showInterstitial);
  }

  void _reshuffle() {
    if (!_playing || _complete) return;
    final total = _size * _size;
    final reshuffled = List<int>.generate(
        total, (index) => index == total - 1 ? 0 : index + 1);
    var blank = total - 1;
    for (var i = 0; i < total * 80; i++) {
      final neighbors = _neighbors(blank);
      final next = neighbors[_random.nextInt(neighbors.length)];
      reshuffled[blank] = reshuffled[next];
      reshuffled[next] = 0;
      blank = next;
    }
    setState(() => _tiles = reshuffled);
  }

  bool _isSolved() => _tiles.asMap().entries.every(
        (entry) =>
            entry.value == (entry.key == _tiles.length - 1 ? 0 : entry.key + 1),
      );

  String _formatTime() {
    final minutes = (_seconds ~/ 60).toString().padLeft(2, '0');
    final seconds = (_seconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Puzzle League')),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(child: _buildContent()),
            const _BannerAdArea(),
          ],
        ),
      ),
    );
  }

  Widget _buildContent() {
    if (_complete) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.emoji_events, size: 72, color: Colors.amber),
            const SizedBox(height: 12),
            const Text('Puzzle complete!',
                style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold)),
            Text('Time: ${_formatTime()}   Moves: $_moves'),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: _startGame,
              icon: const Icon(Icons.refresh),
              label: const Text('Play again'),
            ),
          ],
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(20, 22, 20, 20),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xff08bfe8), Color(0xff5b2ee6)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(28),
            boxShadow: const [
              BoxShadow(color: Color(0x332d125f), blurRadius: 18, offset: Offset(0, 8))
            ],
          ),
          child: const Row(
            children: [
              CircleAvatar(
                radius: 28,
                backgroundColor: Color(0x44ffffff),
                child: Icon(Icons.extension_rounded, color: Colors.white, size: 32),
              ),
              SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Solo Play', style: TextStyle(color: Colors.white, fontSize: 26, fontWeight: FontWeight.w900)),
                    SizedBox(height: 5),
                    Text('Slide, solve, celebrate!', style: TextStyle(color: Colors.white70)),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        const SizedBox(height: 4),
        Text('Build a puzzle from a personal image and solve it privately.',
            style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant)),
        const SizedBox(height: 18),
        const SizedBox(height: 10),
        OutlinedButton.icon(
            onPressed: _selectImage,
            style: OutlinedButton.styleFrom(
              foregroundColor: const Color(0xff5f3b95),
              side: const BorderSide(color: Color(0xff9a65d5), width: 1.5),
              minimumSize: const Size.fromHeight(50),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18)),
            ),
            icon: const Icon(Icons.photo_library_outlined),
            label: Text(_image == null ? 'Choose image' : 'Change image')),
        const SizedBox(height: 14),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
              gradient: const LinearGradient(
                  colors: [Color(0xffd8f7ff), Color(0xffe6d5ff)]),
              borderRadius: BorderRadius.circular(16)),
          child: Row(children: [
            const Icon(Icons.grid_3x3),
            const SizedBox(width: 10),
            Text('Classic $_size x $_size puzzle',
                style: const TextStyle(fontWeight: FontWeight.bold))
          ]),
        ),
        const SizedBox(height: 20),
        if (_playing) _buildBoard() else _buildPreview(),
        if (!_playing && _imageBytes != null) ...[
          const SizedBox(height: 8),
          Center(
              child: TextButton.icon(
                  onPressed: _showOriginalPreview,
                  icon: const Icon(Icons.visibility_outlined),
                  label: const Text('View original image'))),
        ],
        const SizedBox(height: 16),
        if (_playing)
          Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  Text('Time ${_formatTime()}'),
                  Text('Moves $_moves')
                ],
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  TextButton.icon(
                      onPressed: _showOriginalPreview,
                      icon: const Icon(Icons.visibility_outlined),
                      label: const Text('View image')),
                  TextButton.icon(
                      onPressed: _reshuffle,
                      icon: const Icon(Icons.shuffle),
                      label: const Text('Reshuffle')),
                ],
              ),
              if (!kReleaseMode)
                TextButton.icon(
                  onPressed: _forceCompleteForDevelopment,
                  icon: const Icon(Icons.bug_report_outlined),
                  label: const Text('Force complete (development)'),
                ),
            ],
          ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: _startGame,
          style: FilledButton.styleFrom(
              backgroundColor: const Color(0xffd72cf2),
              foregroundColor: Colors.white,
              minimumSize: const Size.fromHeight(54),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18))),
          icon: const Icon(Icons.play_arrow),
          label: Text(_playing ? 'Restart puzzle' : 'Start puzzle'),
        ),
      ],
    );
  }

  Widget _buildPreview() {
    return SizedBox(
      height: 230,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: const LinearGradient(
              colors: [Color(0xffdff7ff), Color(0xffffe6f4)]),
          borderRadius: BorderRadius.circular(16),
        ),
        child: _imageBytes == null
            ? const Center(
                child: Text('Choose an image to begin',
                    textAlign: TextAlign.center))
            : ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Image.memory(
                  _imageBytes!,
                  fit: BoxFit.cover,
                  errorBuilder: (context, error, stackTrace) =>
                      const Center(child: Text('Unable to display this image')),
                ),
              ),
      ),
    );
  }

  Widget _buildBoard() {
    return AspectRatio(
      aspectRatio: 1,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanEnd: (details) => _swipeMove(details.velocity.pixelsPerSecond),
        child: GridView.builder(
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate:
              SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: _size),
          itemCount: _tiles.length,
          itemBuilder: (context, index) {
          final tile = _tiles[index];
          if (tile == 0) return const SizedBox.shrink();
          final tileRow = (tile - 1) ~/ _size;
          final tileCol = (tile - 1) % _size;
          return InkWell(
            onTap: () => _move(index),
            child: Container(
              margin: const EdgeInsets.all(2),
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(6),
                  color: Colors.deepPurple),
              child: _image == null
                  ? Center(
                      child: Text('$tile',
                          style: const TextStyle(
                              color: Colors.white, fontSize: 20)))
                  : LayoutBuilder(
                      builder: (context, constraints) {
                        final board = constraints.maxWidth * _size;
                        final cell = constraints.maxWidth;
                        return ClipRect(
                          child: SizedBox(
                            width: cell,
                            height: cell,
                            child: OverflowBox(
                              alignment: Alignment.topLeft,
                              maxWidth: board,
                              maxHeight: board,
                              child: Transform.translate(
                                offset:
                                    Offset(-tileCol * cell, -tileRow * cell),
                                child: Image.memory(_imageBytes!,
                                    width: board,
                                    height: board,
                                    fit: BoxFit.cover),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          );
          },
        ),
      ),
    );
  }
}
