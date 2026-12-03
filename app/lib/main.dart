import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'screens/home_shell.dart';
import 'screens/login_screen.dart';
import 'screens/stealth_gate_screen.dart';
import 'services/app_state.dart';
import 'services/background_location_service.dart';
import 'services/firebase_vault_storage.dart';
import 'services/stealth_security_service.dart';
import 'theme/liquid_glass_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await FirebaseVaultStorage.tryInitializeNativeFirebase();
  await BackgroundLocationManager.initialize();
  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => StealthSecurityService()..initialize()),
        ChangeNotifierProvider(create: (_) => AppState()..bootstrap()),
      ],
      child: const PairChatApp(),
    ),
  );
}

class PairChatApp extends StatefulWidget {
  const PairChatApp({super.key});

  @override
  State<PairChatApp> createState() => _PairChatAppState();
}

class _PairChatAppState extends State<PairChatApp> with WidgetsBindingObserver {
  final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();
  bool _biometricDialogOpen = false;
  StealthModeState? _lastStealthMode;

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
    final stealth = context.read<StealthSecurityService>();
    // Zero-second auto-lock: the instant app leaves foreground or screen turns off,
    // immediately snap back to innocent Calculator disguise (except during OS biometric prompt).
    if (stealth.autoLockOnPause &&
        !stealth.isAuthenticating &&
        (state == AppLifecycleState.paused || state == AppLifecycleState.hidden)) {
      stealth.lockToCalculator();
    }
  }

  void _maybeAskBiometricSetup(BuildContext context, StealthSecurityService stealth) {
    if (_biometricDialogOpen || !stealth.shouldAskToEnableBiometrics) return;
    _biometricDialogOpen = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        if (!mounted || !context.mounted) return;
        final choice = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => AlertDialog(
            title: const Text('Barmoq izi / Face ID qo‘yilsinmi?'),
            content: const Text(
              'Qurilmangiz barmoq izi / Face ID himoyasini qo‘llab-quvvatlaydi.\n\n'
              'Agar yoqsangiz, Kalkulyator ekranida "=" tugmasini uzoq bosib turib '
              'po.me ga tezkor va yashirin kira olasiz (ekranda hech qanday barmoq izi belgisi ko‘rinmaydi).',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Yo‘q, faqat parol'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Ha, barmoq izini yoqish'),
              ),
            ],
          ),
        );
        await stealth.respondToBiometricPrompt(enable: choice == true);
      } finally {
        _biometricDialogOpen = false;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final stealth = context.watch<StealthSecurityService>();
    final apple = state.isAppleLiquidGlass;

    // Pop any pushed routes (ChatScreen, FullMapScreen, CallScreen, CameraRequestScreen)
    // whenever stealth mode locks to calculator or switches to decoy notes!
    if (_lastStealthMode != stealth.mode) {
      final prev = _lastStealthMode;
      _lastStealthMode = stealth.mode;
      if (prev == StealthModeState.realPome && stealth.mode != StealthModeState.realPome) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final activeCall = state.activeCall;
          if (activeCall != null) {
            if (activeCall.isIncoming && activeCall.status == 'ringing') {
              state.declineIncomingCall(partnerId: activeCall.partnerId, callId: activeCall.callId);
            } else {
              state.endActiveCall(partnerId: activeCall.partnerId, callId: activeCall.callId);
            }
          }
          final cam = state.cameraSession;
          if (cam != null) {
            if (cam.isIncomingRequest && cam.status == 'pending') {
              state.declineCameraRequest(partnerId: cam.partnerId, sessionId: cam.sessionId);
            } else {
              state.stopCameraSession(
                partnerId: cam.partnerId,
                sessionId: cam.sessionId,
                reason: 'stealth_locked',
              );
            }
          }
          _navKey.currentState?.popUntil((route) => route.isFirst);
        });
      }
    }

    Widget rootScreen;
    if (!stealth.loaded) {
      rootScreen = const Scaffold(
        backgroundColor: Colors.black,
        body: Center(child: CircularProgressIndicator(color: Colors.white)),
      );
    } else if (stealth.mode == StealthModeState.calculatorGate) {
      rootScreen = const StealthCalculatorScreen();
    } else if (stealth.mode == StealthModeState.decoyNotes) {
      rootScreen = const DecoyNotesScreen();
    } else {
      rootScreen = Builder(
        builder: (innerCtx) {
          _maybeAskBiometricSetup(innerCtx, stealth);
          if (state.initializing) {
            return Scaffold(
              body: apple
                  ? const LiquidGlassBackdrop(
                      child: Center(child: CircularProgressIndicator(color: Colors.white)),
                    )
                  : const Center(child: CircularProgressIndicator()),
            );
          }
          return state.isLoggedIn ? const HomeShell() : const LoginScreen();
        },
      );
    }

    return MaterialApp(
      navigatorKey: _navKey,
      title: 'po.me',
      debugShowCheckedModeBanner: false,
      theme: apple ? LiquidGlassTheme.buildIosTheme() : LiquidGlassTheme.buildAndroidTheme(),
      home: rootScreen,
    );
  }
}
