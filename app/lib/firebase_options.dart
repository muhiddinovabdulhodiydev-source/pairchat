import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb, TargetPlatform;

/// Firebase configuration for `pochat-2cda4` (Android, iOS, macOS, Web).
class DefaultFirebaseOptions {
  static FirebaseOptions get currentPlatform {
    if (kIsWeb) {
      return web;
    }
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return android;
      case TargetPlatform.iOS:
      case TargetPlatform.macOS:
        return apple;
      default:
        return web;
    }
  }

  static const FirebaseOptions android = FirebaseOptions(
    apiKey: 'AIzaSyAcwQdihpZGlHSYDTSSC6gbijDy-KrM91o',
    appId: '1:859828804946:android:e45d90b905fbe8bbd3ae8b',
    messagingSenderId: '859828804946',
    projectId: 'pochat-2cda4',
    databaseURL: 'https://pochat-2cda4-default-rtdb.firebaseio.com',
    storageBucket: 'pochat-2cda4.firebasestorage.app',
  );

  static const FirebaseOptions apple = FirebaseOptions(
    apiKey: 'AIzaSyDE0EAlpUPHXeqltikfFs8JYOVfPM8zZE0',
    appId: '1:859828804946:ios:bd0afe74effae14ad3ae8b',
    messagingSenderId: '859828804946',
    projectId: 'pochat-2cda4',
    databaseURL: 'https://pochat-2cda4-default-rtdb.firebaseio.com',
    storageBucket: 'pochat-2cda4.firebasestorage.app',
    iosBundleId: 'me.po.pairChat',
  );

  static const FirebaseOptions web = FirebaseOptions(
    apiKey: 'AIzaSyAcwQdihpZGlHSYDTSSC6gbijDy-KrM91o',
    appId: '1:859828804946:android:e45d90b905fbe8bbd3ae8b',
    messagingSenderId: '859828804946',
    projectId: 'pochat-2cda4',
    databaseURL: 'https://pochat-2cda4-default-rtdb.firebaseio.com',
    storageBucket: 'pochat-2cda4.firebasestorage.app',
  );
}
