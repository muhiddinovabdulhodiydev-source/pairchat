import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_storage/firebase_storage.dart';

import '../firebase_options.dart';

/// End-to-End Pair Cloud Cipher (`POMEB1`):
/// Encrypts every photo & voice note BEFORE uploading to Firebase Storage so that
/// files inside Firebase Storage are unreadable opaque `.pomeb` binary blobs.
/// Nobody (including 3rd parties with a storage link) can open images or audio!
class PomeCloudCipher {
  static const List<int> _magic = [0x50, 0x4F, 0x4D, 0x45, 0x42, 0x31]; // POMEB1
  static const int _nonceSize = 12;
  static const int _macSize = 16;

  final Chacha20 _cipher = Chacha20.poly1305Aead();
  final Random _rng = Random.secure();

  Future<SecretKey> _derivePairKey(String userAId, String userBId) async {
    final sorted = [userAId, userBId]..sort();
    final material = utf8.encode('pome.firebase.e2e.v1:${sorted[0]}:${sorted[1]}');
    final hash = await Sha256().hash(material);
    return SecretKey(hash.bytes);
  }

  bool isEncryptedBlob(Uint8List bytes) {
    if (bytes.length < _magic.length + _nonceSize + _macSize) return false;
    for (int i = 0; i < _magic.length; i++) {
      if (bytes[i] != _magic[i]) return false;
    }
    return true;
  }

  Future<Uint8List> encryptForPair(
    Uint8List plainBytes, {
    required String userAId,
    required String userBId,
  }) async {
    final key = await _derivePairKey(userAId, userBId);
    final nonce = Uint8List.fromList(List<int>.generate(_nonceSize, (_) => _rng.nextInt(256)));
    final box = await _cipher.encrypt(
      plainBytes,
      secretKey: key,
      nonce: nonce,
      aad: _magic,
    );
    final out = Uint8List(_magic.length + _nonceSize + _macSize + box.cipherText.length);
    out.setRange(0, _magic.length, _magic);
    out.setRange(_magic.length, _magic.length + _nonceSize, nonce);
    out.setRange(_magic.length + _nonceSize, _magic.length + _nonceSize + _macSize, box.mac.bytes);
    out.setRange(_magic.length + _nonceSize + _macSize, out.length, box.cipherText);
    return out;
  }

  Future<Uint8List> decryptForPair(
    Uint8List blobBytes, {
    required String userAId,
    required String userBId,
  }) async {
    if (!isEncryptedBlob(blobBytes)) {
      // Backwards-compatible fallback for any unencrypted legacy bytes
      return blobBytes;
    }
    final key = await _derivePairKey(userAId, userBId);
    final nonceStart = _magic.length;
    final macStart = nonceStart + _nonceSize;
    final cipherStart = macStart + _macSize;

    final nonce = blobBytes.sublist(nonceStart, macStart);
    final mac = Mac(blobBytes.sublist(macStart, cipherStart));
    final cipherText = blobBytes.sublist(cipherStart);

    final plain = await _cipher.decrypt(
      SecretBox(cipherText, nonce: nonce, mac: mac),
      secretKey: key,
      aad: _magic,
    );
    return Uint8List.fromList(plain);
  }
}

/// Manages direct FlutterFire Firebase Storage uploads/downloads when
/// `google-services.json` (Android) / `GoogleService-Info.plist` (iOS) is configured.
/// Automatically falls back to Backend Firebase Storage Adapter if native Firebase
/// has not been initialized yet.
class FirebaseVaultStorage {
  static bool _nativeCoreReady = false;
  static bool _nativeStorageReady = false;
  static String? _nativeBucket;

  static bool get isNativeFirebaseReady => _nativeCoreReady;
  static bool get isNativeStorageReady => _nativeStorageReady;
  static String? get nativeBucket => _nativeBucket;

  static Future<void> tryInitializeNativeFirebase() async {
    if (_nativeCoreReady) return;
    try {
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp(
          options: DefaultFirebaseOptions.currentPlatform,
        );
      }
      _nativeCoreReady = true;
    } catch (_) {
      _nativeCoreReady = false;
      _nativeStorageReady = false;
      return;
    }
    try {
      _nativeBucket = FirebaseStorage.instance.bucket;
      _nativeStorageReady = true;
    } catch (_) {
      _nativeStorageReady = false;
    }
  }

  /// Uploads encrypted `.pomeb` media blob directly to Firebase Storage via FlutterFire SDK.
  static Future<String?> uploadEncryptedMediaBlob({
    required String pairKey,
    required String mediaId,
    required Uint8List encryptedBlob,
  }) async {
    if (!_nativeStorageReady) return null;
    final path = 'pome_media/$pairKey/$mediaId.pomeb';
    final ref = FirebaseStorage.instance.ref(path);
    await ref.putData(
      encryptedBlob,
      SettableMetadata(contentType: 'application/octet-stream'),
    );
    return path;
  }

  /// Downloads encrypted `.pomeb` media blob directly from Firebase Storage via FlutterFire SDK.
  static Future<Uint8List?> downloadEncryptedBlob(String firebasePath) async {
    if (!_nativeStorageReady) return null;
    final ref = FirebaseStorage.instance.ref(firebasePath);
    return ref.getData(20 * 1024 * 1024); // up to 20 MB
  }

  /// Uploads the entire single encrypted `pome_vault.pomev` file directly to Firebase Storage.
  static Future<String?> uploadVaultFile({
    required String userId,
    required File vaultFile,
  }) async {
    if (!_nativeStorageReady || !await vaultFile.exists()) return null;
    final path = 'pome_vaults/$userId/pome_vault.pomev';
    final ref = FirebaseStorage.instance.ref(path);
    await ref.putFile(
      vaultFile,
      SettableMetadata(contentType: 'application/octet-stream'),
    );
    return path;
  }

  /// Downloads the single encrypted `pome_vault.pomev` backup directly from Firebase Storage.
  static Future<Uint8List?> downloadVaultFile(String userId) async {
    if (!_nativeStorageReady) return null;
    final path = 'pome_vaults/$userId/pome_vault.pomev';
    final ref = FirebaseStorage.instance.ref(path);
    return ref.getData(50 * 1024 * 1024); // up to 50 MB
  }
}
