import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'secure_store.dart';

enum StealthModeState {
  /// Locked disguise screen: sleek working Calculator (default on every launch & app resume).
  calculatorGate,

  /// Decoy PIN (1st password, default "1111") -> Harmless everyday Notes & To-Do app!
  decoyNotes,

  /// Real po.me PIN (2nd password, default "2026") or Biometric -> Real po.me Lovers Chat!
  realPome,
}

class DecoyNote {
  final String id;
  final String title;
  final String body;
  final DateTime updatedAt;

  const DecoyNote({
    required this.id,
    required this.title,
    required this.body,
    required this.updatedAt,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'body': body,
        'updatedAt': updatedAt.toIso8601String(),
      };

  factory DecoyNote.fromJson(Map<String, dynamic> json) => DecoyNote(
        id: (json['id'] ?? '').toString(),
        title: (json['title'] ?? '').toString(),
        body: (json['body'] ?? '').toString(),
        updatedAt: DateTime.tryParse((json['updatedAt'] ?? '').toString()) ?? DateTime.now(),
      );
}

/// Maximum-Stealth Security Controller for po.me:
/// - Dual-PIN protection:
///     * 1st PIN (Decoy, default `1111`) -> opens harmless everyday "Kundalik Eslatmalar" app
///     * 2nd PIN (Real po.me, default `2026`) -> opens real `po.me` secret chat
///     * Any other input in Calculator -> computes real math with ZERO "wrong password" giveaway!
/// - Hardware Biometric (Fingerprint / Face ID) auto-detection + first-time opt-in prompt.
/// - Instant Auto-Lock on background/screen-off + 1-tap Panic Escape to Decoy Notes.
class StealthSecurityService extends ChangeNotifier {
  static const String _kRealPin = 'pome_stealth_real_pin';
  static const String _kDecoyPin = 'pome_stealth_decoy_pin';
  static const String _kBiometricEnabled = 'pome_stealth_biometric_enabled';
  static const String _kBiometricPrompted = 'pome_stealth_biometric_prompted';
  static const String _kAutoLockOnPause = 'pome_stealth_autolock';
  static const String _kStealthEnabled = 'pome_stealth_enabled';
  static const String _kFirstLoginDone = 'pome_first_login_done';
  static const String _kDecoyNotes = 'pome_decoy_notes_list';

  final LocalAuthentication _localAuth = LocalAuthentication();

  StealthModeState mode = StealthModeState.calculatorGate;
  String realPin = '2026';
  String decoyPin = '1111';
  bool stealthEnabled = true;
  bool firstLoginDone = false;
  bool autoLockOnPause = true;
  bool biometricSupported = false;
  bool biometricEnabled = false;
  bool biometricAlreadyPrompted = false;
  bool loaded = false;

  List<DecoyNote> decoyNotes = [];

  bool get shouldAskToEnableBiometrics =>
      mode == StealthModeState.realPome &&
      biometricSupported &&
      !biometricEnabled &&
      !biometricAlreadyPrompted;

  Future<void> initialize() async {
    final prefs = await SharedPreferences.getInstance();
    // PINs live ONLY in hardware-backed secure storage (Android Keystore / iOS Keychain).
    // Legacy plaintext values are migrated once and then deleted from SharedPreferences.
    realPin = await SecureStore.readMigratingFromPrefs(_kRealPin) ?? '2026';
    decoyPin = await SecureStore.readMigratingFromPrefs(_kDecoyPin) ?? '1111';
    stealthEnabled = prefs.getBool(_kStealthEnabled) ?? true;
    autoLockOnPause = prefs.getBool(_kAutoLockOnPause) ?? true;
    biometricEnabled = prefs.getBool(_kBiometricEnabled) ?? false;
    biometricAlreadyPrompted = prefs.getBool(_kBiometricPrompted) ?? false;
    // A device that already has a saved session has logged in before, so the
    // calculator gate should guard it. A brand-new install has never logged in:
    // show the login screen directly instead of hiding it behind the gate,
    // otherwise a new user can never reach login ("kira bo'lmayapti").
    firstLoginDone = prefs.getBool(_kFirstLoginDone) ??
        (prefs.getString('pairchat_auth_token') != null);

    await _loadDecoyNotes(prefs);
    await _checkBiometricHardware();

    mode = (stealthEnabled && firstLoginDone)
        ? StealthModeState.calculatorGate
        : StealthModeState.realPome;
    loaded = true;
    notifyListeners();
  }

  /// Marks that a successful login has happened on this device, so from the
  /// next launch the calculator gate protects the account as intended.
  Future<void> markFirstLoginDone() async {
    if (firstLoginDone) return;
    firstLoginDone = true;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kFirstLoginDone, true);
  }

  Future<void> _checkBiometricHardware() async {
    if (kIsWeb) {
      biometricSupported = false;
      return;
    }
    try {
      final supported = await _localAuth.isDeviceSupported();
      final canCheck = await _localAuth.canCheckBiometrics;
      final available = await _localAuth.getAvailableBiometrics();
      biometricSupported = supported && (canCheck || available.isNotEmpty);
    } catch (_) {
      biometricSupported = false;
    }
  }

  Future<void> _loadDecoyNotes(SharedPreferences prefs) async {
    final raw = prefs.getString(_kDecoyNotes);
    if (raw != null && raw.isNotEmpty) {
      try {
        final list = jsonDecode(raw) as List<dynamic>;
        decoyNotes = list.map((e) => DecoyNote.fromJson(e as Map<String, dynamic>)).toList();
        return;
      } catch (_) {}
    }
    // Realistic innocent default notes so decoy mode looks 100% authentic immediately!
    final now = DateTime.now();
    decoyNotes = [
      DecoyNote(
        id: 'n1',
        title: 'Bozor ro‘yxati',
        body: '• Sut 1 litr\n• Non 2 dona\n• Olma va banan\n• Choy va shakar',
        updatedAt: now.subtract(const Duration(hours: 3)),
      ),
      DecoyNote(
        id: 'n2',
        title: 'Dars va kurs rejalari',
        body: 'Dushanba: Ingliz tili 15:00\nChorshanba: Matematika takrorlash\nJuma: Kitobxona',
        updatedAt: now.subtract(const Duration(days: 1)),
      ),
      DecoyNote(
        id: 'n3',
        title: 'O‘qish kerak bo‘lgan kitoblar',
        body: '1. O‘tkan kunlar\n2. Atom odatlar\n3. Alkimyogar',
        updatedAt: now.subtract(const Duration(days: 3)),
      ),
    ];
  }

  /// Evaluates a PIN entered into the Calculator before `=` is pressed.
  /// Returns true if a secret vault mode was unlocked, false if it's normal math!
  bool tryUnlockWithPin(String entered) {
    final clean = entered.trim();
    if (clean == realPin) {
      mode = StealthModeState.realPome;
      notifyListeners();
      return true;
    }
    if (clean == decoyPin) {
      mode = StealthModeState.decoyNotes;
      notifyListeners();
      return true;
    }
    return false;
  }

  /// True while an OS Face ID / BiometricPrompt dialog is active, so
  /// AppLifecycleState.paused does not auto-lock mid-authentication.
  bool isAuthenticating = false;

  /// Attempts native Fingerprint / Face ID authentication to unlock real `po.me`.
  Future<bool> tryUnlockWithBiometrics() async {
    if (!biometricSupported || !biometricEnabled) return false;
    isAuthenticating = true;
    try {
      final ok = await _localAuth.authenticate(
        localizedReason: 'Shaxsiy bo‘limni ochish uchun barmoq izi yoki Face ID ni tasdiqlang',
        options: const AuthenticationOptions(
          biometricOnly: true,
          stickyAuth: true,
        ),
      );
      if (ok) {
        mode = StealthModeState.realPome;
        notifyListeners();
      }
      return ok;
    } catch (_) {
      return false;
    } finally {
      isAuthenticating = false;
    }
  }

  /// Called when user responds to the first-time Biometric opt-in prompt.
  Future<void> respondToBiometricPrompt({required bool enable}) async {
    final prefs = await SharedPreferences.getInstance();
    biometricAlreadyPrompted = true;
    await prefs.setBool(_kBiometricPrompted, true);

    if (enable && biometricSupported) {
      isAuthenticating = true;
      try {
        final verified = await _localAuth.authenticate(
          localizedReason: 'Barmoq izi / Face ID himoyasini yoqishni tasdiqlang',
          options: const AuthenticationOptions(biometricOnly: true, stickyAuth: true),
        );
        biometricEnabled = verified;
        await prefs.setBool(_kBiometricEnabled, verified);
      } catch (_) {
        biometricEnabled = false;
        await prefs.setBool(_kBiometricEnabled, false);
      } finally {
        isAuthenticating = false;
      }
    } else {
      biometricEnabled = false;
      await prefs.setBool(_kBiometricEnabled, false);
    }
    notifyListeners();
  }

  Future<void> setBiometricEnabled(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    if (value && biometricSupported) {
      isAuthenticating = true;
      try {
        final ok = await _localAuth.authenticate(
          localizedReason: 'Barmoq izini yoqish uchun tasdiqlang',
          options: const AuthenticationOptions(biometricOnly: true, stickyAuth: true),
        );
        biometricEnabled = ok;
      } catch (_) {
        biometricEnabled = false;
      } finally {
        isAuthenticating = false;
      }
    } else {
      biometricEnabled = false;
    }
    biometricAlreadyPrompted = true;
    await prefs.setBool(_kBiometricEnabled, biometricEnabled);
    await prefs.setBool(_kBiometricPrompted, true);
    notifyListeners();
  }

  Future<void> updatePins({required String newRealPin, required String newDecoyPin}) async {
    final r = newRealPin.trim();
    final d = newDecoyPin.trim();
    if (r.length < 4 || d.length < 4) {
      throw Exception('Har ikkala parol kamida 4 ta raqamdan iborat bo‘lishi kerak');
    }
    if (!RegExp(r'^[0-9]+$').hasMatch(r) || !RegExp(r'^[0-9]+$').hasMatch(d)) {
      throw Exception('Parollar faqat raqamlardan iborat bo‘lishi kerak (kalkulyator uchun)');
    }
    if (r == d) {
      throw Exception('po.me paroli va 1-chi (chalg‘ituvchi) parol bir xil bo‘lishi mumkin emas');
    }
    final prevReal = realPin;
    await SecureStore.write(_kRealPin, r);
    try {
      await SecureStore.write(_kDecoyPin, d);
    } catch (_) {
      await SecureStore.write(_kRealPin, prevReal);
      rethrow;
    }
    realPin = r;
    decoyPin = d;
    notifyListeners();
  }

  Future<void> setAutoLockOnPause(bool value) async {
    autoLockOnPause = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kAutoLockOnPause, value);
    notifyListeners();
  }

  /// Instantly locks back to the innocent Calculator disguise (e.g. when app goes to background).
  void lockToCalculator() {
    if (!stealthEnabled) return;
    if (mode != StealthModeState.calculatorGate) {
      mode = StealthModeState.calculatorGate;
      notifyListeners();
    }
  }

  /// Instant Panic Escape: snaps immediately to harmless "Kundalik Eslatmalar" decoy screen!
  void panicSwitchToDecoy() {
    mode = StealthModeState.decoyNotes;
    notifyListeners();
  }

  Future<void> addDecoyNote(String title, String body) async {
    final note = DecoyNote(
      id: 'n_${DateTime.now().millisecondsSinceEpoch}',
      title: title.trim().isEmpty ? 'Yangi eslatma' : title.trim(),
      body: body.trim(),
      updatedAt: DateTime.now(),
    );
    decoyNotes.insert(0, note);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kDecoyNotes, jsonEncode(decoyNotes.map((e) => e.toJson()).toList()));
    notifyListeners();
  }

  Future<void> deleteDecoyNote(String id) async {
    decoyNotes.removeWhere((n) => n.id == id);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kDecoyNotes, jsonEncode(decoyNotes.map((e) => e.toJson()).toList()));
    notifyListeners();
  }
}
