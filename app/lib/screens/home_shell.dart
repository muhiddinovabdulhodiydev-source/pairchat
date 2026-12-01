import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/models.dart';
import '../services/app_state.dart';
import '../theme/liquid_glass_theme.dart';
import 'call_screen.dart';
import 'camera_request_screen.dart';
import 'chats_list_screen.dart';
import 'full_map_screen.dart';
import 'settings_screen.dart';
import 'superadmin_screen.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  int _tabIndex = 0;
  String? _shownCallId;
  String? _shownCameraSessionId;
  bool _consentPromptOpen = false;
  bool _consentCheckScheduled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      setState(() {});
    }
  }

  /// Every 15 days (after expiry or after a declined renewal) the camera owner
  /// is explicitly asked again. Active grants never show a per-session prompt.
  Future<void> _maybePromptCameraConsent(AppState state) async {
    if (_consentPromptOpen || !mounted || state.chats.isEmpty) return;
    final partner = state.chats.first.partner;
    final grant = state.myCameraGrants[partner.id];
    if (grant?.active == true) return;

    final prefs = await SharedPreferences.getInstance();
    final key = 'camera_consent_prompt_${partner.id}';
    final lastPrompt = DateTime.tryParse(prefs.getString(key) ?? '');
    if (grant == null && lastPrompt == null) return;
    final now = DateTime.now();
    if (lastPrompt != null && now.difference(lastPrompt).inDays < 15) return;
    if (!mounted) return;

    _consentPromptOpen = true;
    await prefs.setString(key, now.toIso8601String());
    if (!mounted) {
      _consentPromptOpen = false;
      return;
    }
    final accepted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Kamera ruxsati (15 kun)'),
        content: Text(
          'Sizning kamerangiz va mikrofoningizni ilova faol (ochiq) vaqtida '
          '${partner.displayName} ishlatishga rozimisiz?\n\n'
          'Rozilik 15 kun amal qiladi. Kamera va mikrofon faqat ilova ochiq '
          '(oldi planda) bo‘lganda ishlaydi, ekranda qizil "KAMERA + MIKROFON '
          'YOQILGAN" belgisi ko‘rinadi va istalgan payt "To‘xtatish" bilan '
          'o‘chirasiz. Ilovadan chiqsangiz darhol o‘chadi.\n\n'
          'Ruxsatni Sozlamalar → "Kamera ruxsati" orqali bekor qilasiz.\n\n'
          '15 kunlik ruxsat berasizmi?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Yo‘q'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Ha, 15 kunga'),
          ),
        ],
      ),
    );
    _consentPromptOpen = false;
    if (accepted == true) {
      try {
        await state.grantCameraConsent(partner.id, days: 15);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('15 kunlik kamera ruxsati saqlandi')),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Ruxsatni saqlab bo‘lmadi: $e')),
          );
        }
      }
    }
  }

  void _scheduleConsentCheck(AppState state) {
    if (_consentPromptOpen || _consentCheckScheduled) return;
    if (!state.cameraConsentsLoaded) return;
    _consentCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _consentCheckScheduled = false;
      if (!mounted) return;
      await _maybePromptCameraConsent(state);
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final apple = state.isAppleLiquidGlass;
    final isAdmin = state.isSuperadmin;

    // Pop unmistakable Incoming Call Screen whenever partner sends a video/audio call invite
    final incoming = state.activeCall;
    if (incoming != null &&
        incoming.isIncoming &&
        incoming.status == 'ringing' &&
        _shownCallId != incoming.callId) {
      _shownCallId = incoming.callId;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final partner = state.chats
                .where((c) => c.partner.id == incoming.partnerId)
                .firstOrNull
                ?.partner ??
            UserModel(
              id: incoming.partnerId,
              username: incoming.partnerName,
              displayName: incoming.partnerName,
              role: 'user',
              avatarColor: '#FF2D6B',
              active: true,
              online: true,
            );
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => CallScreen(
              partner: partner,
              callId: incoming.callId,
              isVideo: incoming.isVideo,
              isIncoming: true,
            ),
          ),
        );
      });
    }

    // Pop the Foreground-Only Camera screen whenever partner requests camera access,
    // or when an active 15-day consent auto-connects this device.
    final incomingCam = state.cameraSession;
    final isLiveForeground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    final incomingCamNeedsScreen = incomingCam != null &&
        incomingCam.isIncomingRequest &&
        isLiveForeground &&
        _shownCameraSessionId != incomingCam.sessionId &&
        (incomingCam.status == 'pending' ||
            (incomingCam.status == 'approved' && incomingCam.autoApproved));
    if (incomingCamNeedsScreen) {
      _shownCameraSessionId = incomingCam.sessionId;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final partner = state.chats
                .where((c) => c.partner.id == incomingCam.partnerId)
                .firstOrNull
                ?.partner ??
            UserModel(
              id: incomingCam.partnerId,
              username: incomingCam.partnerName,
              displayName: incomingCam.partnerName,
              role: 'user',
              avatarColor: '#FF2D6B',
              active: true,
              online: true,
            );
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => CameraRequestScreen(
              partner: partner,
              sessionId: incomingCam.sessionId,
              isIncomingRequest: true,
              autoApproved: incomingCam.autoApproved,
            ),
          ),
        );
      });
    }

    _scheduleConsentCheck(state);

    final pages = <Widget>[
      const ChatsListScreen(),
      if (isAdmin) const SuperadminScreen() else const FullMapScreen(embedded: true),
      const SettingsScreen(),
    ];

    final navItems = <({IconData icon, String label})>[
      (icon: AdaptiveIcons.chat(apple), label: 'Suhbatlar'),
      if (isAdmin)
        (icon: AdaptiveIcons.admin(apple), label: 'Superadmin')
      else
        (icon: AdaptiveIcons.map(apple), label: 'Lokatsiya'),
      (icon: AdaptiveIcons.settings(apple), label: 'Sozlamalar'),
    ];

    final safeIndex = _tabIndex.clamp(0, pages.length - 1);

    if (apple) {
      return Scaffold(
        extendBody: true,
        body: LiquidGlassBackdrop(
          child: SafeArea(
            bottom: false,
            child: IndexedStack(
              index: safeIndex,
              children: pages,
            ),
          ),
        ),
        bottomNavigationBar: LiquidGlassPillNavBar(
          currentIndex: safeIndex,
          onTap: (i) => setState(() => _tabIndex = i),
          items: navItems,
        ),
      );
    }

    // Standard, crisp Android Material 3 shell
    return Scaffold(
      body: SafeArea(
        child: IndexedStack(
          index: safeIndex,
          children: pages,
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: safeIndex,
        onDestinationSelected: (i) => setState(() => _tabIndex = i),
        destinations: navItems
            .map((e) => NavigationDestination(icon: Icon(e.icon), label: e.label))
            .toList(),
      ),
    );
  }
}
