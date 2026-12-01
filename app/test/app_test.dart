import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:pair_chat/models/models.dart';
import 'package:pair_chat/screens/camera_request_screen.dart';
import 'package:pair_chat/screens/login_screen.dart';
import 'package:pair_chat/screens/stealth_gate_screen.dart';
import 'package:pair_chat/services/app_state.dart';
import 'package:pair_chat/services/firebase_vault_storage.dart';
import 'package:pair_chat/services/pome_vault.dart';
import 'package:pair_chat/services/stealth_security_service.dart';
import 'package:pair_chat/theme/liquid_glass_theme.dart';
import 'package:pair_chat/widgets/love_message_effect.dart';

void main() {
  test('Haversine distance calculation between Tashkent landmarks', () {
    final amirTemur = LocationPoint(
      userId: 'u1',
      lat: 41.3111,
      lng: 69.2797,
      updatedAt: DateTime.now(),
    );
    final chorsu = LocationPoint(
      userId: 'u2',
      lat: 41.3264,
      lng: 69.2348,
      updatedAt: DateTime.now(),
    );
    final meters = amirTemur.distanceMetersTo(chorsu);
    expect(meters, greaterThan(3500));
    expect(meters, lessThan(4600));
    expect(LocationPoint.formatDistance(420), '420 m');
    expect(LocationPoint.formatDistance(2450), '2.5 km');
  });

  test('PomeVaultEngine single-file .pomev encryption, privacy, tamper resistance, and speed', () async {
    final tmpDir = await Directory.systemTemp.createTemp('pome_vault_test_');
    try {
      final vaultFile = File('${tmpDir.path}/pome_vault.pomev');
      final keyA = Uint8List.fromList(List<int>.generate(32, (i) => (i * 7 + 13) & 0xFF));
      final wrongKey = Uint8List.fromList(List<int>.generate(32, (i) => (i * 11 + 5) & 0xFF));

      final vault = PomeVaultEngine();
      await vault.initialize(customFile: vaultFile, customMasterKey: keyA);

      // 1. Store chat message, fake JPEG photo (with FF D8 FF E0 header), and voice audio inside ONE file
      const secretText = 'Salom sevgilim, bugun soat 19:00 da uchrashamiz!';
      await vault.putMessageJson('m1', 'partner_1', {
        'id': 'm1',
        'senderId': 'me',
        'receiverId': 'partner_1',
        'type': 'text',
        'text': secretText,
        'createdAt': DateTime.now().toIso8601String(),
      });

      final fakeJpeg = Uint8List.fromList([
        0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, ...utf8.encode('JFIF_SECRET_PHOTO_PAYLOAD_2026'),
      ]);
      await vault.putImageBytes('img_1', 'partner_1', fakeJpeg);

      final fakeAudio = Uint8List.fromList([
        0x00, 0x00, 0x00, 0x20, ...utf8.encode('ftypM4A_SECRET_VOICE_MESSAGE_AUDIO'),
      ]);
      await vault.putAudioBytes('aud_1', 'partner_1', fakeAudio);

      // 2. Verify ONLY ONE file exists in the vault folder and contains ZERO plaintext leaks
      final filesInDir = tmpDir.listSync();
      expect(filesInDir.length, 1);
      expect(filesInDir.first.path.endsWith('.pomev'), isTrue);

      final rawFileBytes = await vaultFile.readAsBytes();
      final rawLatin1 = latin1.decode(rawFileBytes);
      expect(rawLatin1.startsWith('POMEV1'), isTrue);
      expect(rawLatin1.contains('Salom sevgilim'), isFalse);
      expect(rawLatin1.contains('JFIF_SECRET_PHOTO'), isFalse);
      expect(rawLatin1.contains('SECRET_VOICE_MESSAGE'), isFalse);

      // 3. Re-open from disk with a fresh engine instance (cold read) and check high-speed O(1) decode
      final reader = PomeVaultEngine();
      await reader.initialize(customFile: vaultFile, customMasterKey: keyA);

      final decodedMsgs = await reader.loadMessagesForPartner('partner_1');
      expect(decodedMsgs.length, 1);
      expect(decodedMsgs.first['text'], secretText);

      final decodedImg = await reader.getImageBytes('img_1');
      expect(decodedImg, equals(fakeJpeg));

      final decodedAud = await reader.getAudioBytes('aud_1');
      expect(decodedAud, equals(fakeAudio));

      final stats = await reader.getStats();
      expect(stats.totalRecords, 3);
      expect(stats.messagesCount, 1);
      expect(stats.imagesCount, 1);
      expect(stats.audiosCount, 1);
      // Cold random-access AEAD decode should be super fast
      expect(stats.lastDecodeMs, lessThan(100.0));

      // 4. Verify 3rd party with wrong key CANNOT open the vault
      final intruder = PomeVaultEngine();
      await expectLater(
        () => intruder.initialize(customFile: vaultFile, customMasterKey: wrongKey),
        throwsA(anything),
      );

      // 5. Verify tampering 1 byte in encrypted payload is immediately caught by Poly1305 MAC
      final tampered = Uint8List.fromList(rawFileBytes);
      tampered[45] ^= 0x01;
      await vaultFile.writeAsBytes(tampered, flush: true);

      final tamperedReader = PomeVaultEngine();
      await tamperedReader.initialize(customFile: vaultFile, customMasterKey: keyA);
      await expectLater(
        () => tamperedReader.loadMessagesForPartner('partner_1'),
        throwsA(anything),
      );
    } finally {
      await tmpDir.delete(recursive: true);
    }
  });

  test('PomeCloudCipher encrypts Firebase Storage media blobs (.pomeb) per pair', () async {
    final cipher = PomeCloudCipher();
    final originalVoice = Uint8List.fromList(utf8.encode('RAW_VOICE_AUDIO_FOR_FIREBASE_STORAGE'));

    final blob = await cipher.encryptForPair(
      originalVoice,
      userAId: 'usr_ali',
      userBId: 'usr_malika',
    );

    expect(cipher.isEncryptedBlob(blob), isTrue);
    expect(latin1.decode(blob).contains('RAW_VOICE_AUDIO'), isFalse);

    // Partner (in reverse order userB/userA) decrypts identically
    final decryptedByPartner = await cipher.decryptForPair(
      blob,
      userAId: 'usr_malika',
      userBId: 'usr_ali',
    );
    expect(decryptedByPartner, equals(originalVoice));

    // A 3rd party user cannot decrypt the Firebase Storage blob
    await expectLater(
      () => cipher.decryptForPair(blob, userAId: 'usr_hacker', userBId: 'usr_ali'),
      throwsA(anything),
    );
  });

  testWidgets('Default Love Theme & Instagram Love Hearts burst overlay work', (tester) async {
    final msg = ChatMessage(
      id: 'm_love',
      senderId: 'u1',
      receiverId: 'u2',
      text: 'Salom ❤️',
      createdAt: DateTime.now(),
    );
    expect(msg.effect, 'love');
    expect(msg.hasLoveEffect, isTrue);

    final iosTheme = LiquidGlassTheme.buildIosTheme();
    final androidTheme = LiquidGlassTheme.buildAndroidTheme();
    expect(iosTheme.colorScheme.primary, LiquidGlassTheme.lovePrimary);
    expect(androidTheme.colorScheme.primary, const Color(0xFFE91E63));

    final burstCtrl = LoveBurstController();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 360,
            height: 640,
            child: LoveHeartsOverlay(controller: burstCtrl),
          ),
        ),
      ),
    );
    burstCtrl.trigger();
    await tester.pump(const Duration(milliseconds: 300));
    expect(burstCtrl.burstCount, 1);
    await tester.pump(const Duration(seconds: 2));
    burstCtrl.dispose();
  });

  testWidgets('Dual-PIN Stealth Calculator opens Decoy Notes on 1st PIN and po.me on real PIN', (tester) async {
    final stealth = StealthSecurityService();
    stealth.loaded = true;
    stealth.mode = StealthModeState.calculatorGate;

    // Normal math stays in calculator without exposing vault
    expect(stealth.tryUnlockWithPin('42'), isFalse);
    expect(stealth.mode, StealthModeState.calculatorGate);

    // 1st PIN (Decoy 1111) opens innocent Decoy Notes
    expect(stealth.tryUnlockWithPin('1111'), isTrue);
    expect(stealth.mode, StealthModeState.decoyNotes);

    // Lock back to calculator
    stealth.lockToCalculator();
    expect(stealth.mode, StealthModeState.calculatorGate);

    // 2nd PIN (Real po.me 2026) unlocks real po.me
    expect(stealth.tryUnlockWithPin('2026'), isTrue);
    expect(stealth.mode, StealthModeState.realPome);

    // Panic escape immediately hides into innocent Decoy Notes
    stealth.panicSwitchToDecoy();
    expect(stealth.mode, StealthModeState.decoyNotes);

    // Verify Calculator UI renders and works cleanly
    stealth.lockToCalculator();
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: stealth,
        child: const MaterialApp(home: StealthCalculatorScreen()),
      ),
    );
    expect(find.text('AC'), findsOneWidget);
    expect(find.text('='), findsOneWidget);
    // Tap 1-1-1-1 then = -> switches to Decoy Notes!
    await tester.tap(find.text('1'));
    await tester.tap(find.text('1'));
    await tester.tap(find.text('1'));
    await tester.tap(find.text('1'));
    await tester.tap(find.text('='));
    await tester.pump();
    expect(stealth.mode, StealthModeState.decoyNotes);
  });

  testWidgets('LoginScreen renders in both Apple Liquid Glass and Android Standard modes', (tester) async {
    final state = AppState();
    state.designMode = DesignMode.appleLiquidGlass;

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: state,
        child: MaterialApp(
          theme: LiquidGlassTheme.buildIosTheme(),
          home: const LoginScreen(),
        ),
      ),
    );

    expect(find.text('po.me'), findsOneWidget);
    expect(find.textContaining('Superadmin'), findsOneWidget);
    expect(find.text('Kirish'), findsOneWidget);
    expect(find.byType(LiquidGlassBackdrop), findsOneWidget);

    state.designMode = DesignMode.androidStandard;
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: state,
        child: MaterialApp(
          theme: LiquidGlassTheme.buildAndroidTheme(),
          home: const LoginScreen(),
        ),
      ),
    );
    expect(find.byType(LiquidGlassBackdrop), findsNothing);
    expect(find.text('Kirish'), findsOneWidget);
  });

  testWidgets('CameraRequestScreen enforces explicit consent and foreground-only disclosure', (tester) async {
    final state = AppState();
    const partner = UserModel(
      id: 'u_partner',
      username: 'ali',
      displayName: 'Ali',
      role: 'user',
      avatarColor: '#FF2D6B',
      active: true,
      online: true,
    );

    // 1. Incoming request: receiver sees explicit consent buttons ("15 kunga ruxsat" / "Faqat shu marta ruxsat berish" / "Rad etish") and NO-background notice
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: state,
        child: const MaterialApp(
          home: CameraRequestScreen(
            partner: partner,
            sessionId: 'cam_ui_1',
            isIncomingRequest: true,
          ),
        ),
      ),
    );
    expect(find.textContaining('kamera so‘rovi yubordi'), findsOneWidget);
    expect(find.textContaining('orqa fonda ISHLAMAYDI'), findsOneWidget);
    expect(find.text('15 kunga ruxsat'), findsOneWidget);
    expect(find.text('Faqat shu marta ruxsat berish'), findsOneWidget);
    expect(find.text('Rad etish'), findsOneWidget);

    // 2. Outgoing request: requester waits until partner explicitly grants permission
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: state,
        child: const MaterialApp(
          home: CameraRequestScreen(
            key: ValueKey('cam_ui_2'),
            partner: partner,
            sessionId: 'cam_ui_2',
            isIncomingRequest: false,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('so‘rov yuborildi'), findsOneWidget);
    expect(find.text('Bekor qilish'), findsOneWidget);
    expect(state.cameraSession?.sessionId, 'cam_ui_2');
    expect(state.cameraSession?.status, 'pending');
  });
}
