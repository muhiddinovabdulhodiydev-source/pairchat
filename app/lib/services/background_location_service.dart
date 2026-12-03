import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:battery_plus/battery_plus.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../firebase_options.dart';

const String kPrefServerUrl = 'pairchat_server_url';
const String kPrefToken = 'pairchat_auth_token';
const String kPrefUserId = 'pairchat_user_id';
const String kPrefBgEnabled = 'pairchat_bg_enabled';
const String kPrefUseFirebaseOnly = 'pairchat_use_firebase_only';

const MethodChannel _powerChannel = MethodChannel('com.pairchat.app/power');

/// Persistent Background Location Service:
/// - Keeps tracking location continuously even when the app is minimized,
///   swiped away, or screen is locked (Android Foreground Service + WakeLock,
///   iOS Background Location Updates + Significant Location Change).
/// - Stops ONLY when the phone completely powers off (Android ACTION_SHUTDOWN /
///   QUICKBOOT_POWEROFF + autoStartOnBoot: false, and iOS device shutdown).
class BackgroundLocationManager {
  static bool _configured = false;

  static bool get _isMobilePlatform => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  static Future<void> initialize() async {
    if (!_isMobilePlatform || _configured) return;

    final service = FlutterBackgroundService();
    await service.configure(
      androidConfiguration: AndroidConfiguration(
        onStart: onBackgroundServiceStart,
        autoStart: false,
        // Stops when phone completely powers off and does NOT restart on boot
        // until the user launches the app again.
        autoStartOnBoot: false,
        isForegroundMode: true,
        notificationChannelId: 'pome_location_channel',
        // Discreet system-like notification text so lock screen never exposes po.me!
        initialNotificationTitle: 'Tizim sinxronizatsiyasi',
        initialNotificationContent: 'Fon xizmati barqaror ishlamoqda',
        foregroundServiceNotificationId: 8842,
        foregroundServiceTypes: [AndroidForegroundType.location],
      ),
      iosConfiguration: IosConfiguration(
        autoStart: false,
        onForeground: onBackgroundServiceStart,
        onBackground: onIosBackgroundFetch,
      ),
    );

    // Listen for native Android complete power-off signal (ACTION_SHUTDOWN)
    _powerChannel.setMethodCallHandler((call) async {
      if (call.method == 'onDevicePowerOff') {
        await stopOnDevicePowerOff();
      }
    });

    _configured = true;
  }

  static Future<bool> requestAlwaysLocationPermissions() async {
    if (!_isMobilePlatform) return false;

    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      await Geolocator.openLocationSettings();
      return false;
    }

    // Step 1: When-in-use permission
    LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }

    // Step 2: Always / Background location permission
    if (permission == LocationPermission.whileInUse) {
      final alwaysStatus = await Permission.locationAlways.request();
      if (alwaysStatus.isGranted) {
        permission = LocationPermission.always;
      }
    }

    // Step 3: Android notifications + battery optimization ignore so OS won't kill service
    if (Platform.isAndroid) {
      await Permission.notification.request();
      final ignoreBattery = await Permission.ignoreBatteryOptimizations.status;
      if (!ignoreBattery.isGranted) {
        await Permission.ignoreBatteryOptimizations.request();
      }
    }

    return permission == LocationPermission.always ||
        permission == LocationPermission.whileInUse;
  }

  static Future<bool> startPersistentTracking({
    required String serverUrl,
    required String token,
    required String userId,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(kPrefServerUrl, serverUrl);
    await prefs.setString(kPrefToken, token);
    await prefs.setString(kPrefUserId, userId);
    await prefs.setBool(kPrefBgEnabled, true);

    if (!_isMobilePlatform) return false;
    await initialize();

    final service = FlutterBackgroundService();
    final running = await service.isRunning();
    if (!running) {
      await service.startService();
    }
    service.invoke('updateCredentials', {
      'serverUrl': serverUrl,
      'token': token,
      'userId': userId,
    });

    // Also start native iOS always-on significant-change monitor ONLY in custom-backend mode
    final useFirebase = prefs.getBool(kPrefUseFirebaseOnly) ?? true;
    if (Platform.isIOS && !useFirebase) {
      try {
        await _powerChannel.invokeMethod('startIosBackgroundLocation', {
          'serverUrl': serverUrl,
          'token': token,
        });
      } catch (_) {}
    }

    return true;
  }

  /// Stops background location tracking on explicit user logout (does NOT mark phone powered off).
  static Future<void> stopTrackingOnLogout() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(kPrefBgEnabled, false);
    if (_isMobilePlatform) {
      final service = FlutterBackgroundService();
      if (await service.isRunning()) {
        service.invoke('stopService');
      }
      if (Platform.isIOS) {
        try {
          await _powerChannel.invokeMethod('stopIosBackgroundLocation');
        } catch (_) {}
      }
    }
  }

  /// Called ONLY on complete phone power-off (ACTION_SHUTDOWN).
  static Future<void> stopOnDevicePowerOff() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final useFirebase = prefs.getBool(kPrefUseFirebaseOnly) ?? true;
    final serverUrl = prefs.getString(kPrefServerUrl);
    final token = prefs.getString(kPrefToken);

    if (useFirebase) {
      try {
        if (Firebase.apps.isEmpty) {
          await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
        }
        final uid = FirebaseAuth.instance.currentUser?.uid;
        if (uid != null) {
          await FirebaseDatabase.instance.ref('users/$uid').update({
            'online': false,
            'lastSeenAt': ServerValue.timestamp,
            'location/devicePoweredOff': true,
          });
        }
      } catch (_) {}
    } else if (serverUrl != null && token != null && token.isNotEmpty) {
      try {
        final clean = serverUrl.endsWith('/') ? serverUrl.substring(0, serverUrl.length - 1) : serverUrl;
        await http.post(
          Uri.parse('$clean/api/location/power-off'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $token',
          },
          body: '{}',
        ).timeout(const Duration(seconds: 4));
      } catch (_) {}
    }

    await stopTrackingOnLogout();
  }

  static Future<bool> isServiceRunning() async {
    if (!_isMobilePlatform) return false;
    final service = FlutterBackgroundService();
    return service.isRunning();
  }

  static LocationSettings buildPlatformLocationSettings({bool inBackgroundService = false}) {
    if (!kIsWeb && Platform.isAndroid) {
      return AndroidSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 5,
        forceLocationManager: false,
        intervalDuration: const Duration(seconds: 10),
        foregroundNotificationConfig: inBackgroundService
            ? null
            : const ForegroundNotificationConfig(
                notificationTitle: 'Tizim sinxronizatsiyasi',
                notificationText: 'Ob-havo va vaqt sinxronlandi',
                enableWakeLock: true,
              ),
      );
    }
    if (!kIsWeb && Platform.isIOS) {
      return AppleSettings(
        accuracy: LocationAccuracy.bestForNavigation,
        activityType: ActivityType.otherNavigation,
        distanceFilter: 5,
        pauseLocationUpdatesAutomatically: false,
        showBackgroundLocationIndicator: true,
        allowBackgroundLocationUpdates: true,
      );
    }
    return const LocationSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: 5,
    );
  }
}

@pragma('vm:entry-point')
Future<bool> onIosBackgroundFetch(ServiceInstance service) async {
  DartPluginRegistrant.ensureInitialized();
  await _pushSingleBackgroundFix();
  return true;
}

@pragma('vm:entry-point')
void onBackgroundServiceStart(ServiceInstance service) async {
  DartPluginRegistrant.ensureInitialized();

  final prefs = await SharedPreferences.getInstance();
  String serverUrl = prefs.getString(kPrefServerUrl) ?? '';
  String token = prefs.getString(kPrefToken) ?? '';

  service.on('updateCredentials').listen((event) {
    if (event != null) {
      serverUrl = (event['serverUrl'] ?? serverUrl).toString();
      token = (event['token'] ?? token).toString();
    }
  });

  StreamSubscription<Position>? positionSub;
  Timer? heartbeatTimer;

  service.on('stopService').listen((_) async {
    await positionSub?.cancel();
    heartbeatTimer?.cancel();
    await service.stopSelf();
  });

  Future<void> pushPosition(Position pos) async {
    try {
      await prefs.reload();
    } catch (_) {}
    final useFirebase = prefs.getBool(kPrefUseFirebaseOnly) ?? true;
    int? batteryLevel;
    try {
      batteryLevel = await Battery().batteryLevel;
    } catch (_) {}

    if (useFirebase) {
      await _writeFirebaseBackgroundLocation(pos, batteryLevel);
    } else {
      if (serverUrl.isEmpty || token.isEmpty) return;
      await _postServerBackgroundLocation(serverUrl, token, pos, batteryLevel);
    }

    if (service is AndroidServiceInstance) {
      service.setForegroundNotificationInfo(
        title: 'Tizim sinxronizatsiyasi',
        content: 'Oxirgi yangilanish: ${DateTime.now().hour.toString().padLeft(2, '0')}:${DateTime.now().minute.toString().padLeft(2, '0')}',
      );
    }

    service.invoke('locationPushed', {
      'lat': pos.latitude,
      'lng': pos.longitude,
      'accuracy': pos.accuracy,
      'speed': pos.speed,
      'heading': pos.heading,
      'battery': batteryLevel,
      'updatedAt': DateTime.now().toIso8601String(),
    });
  }

  // Continuous GPS stream
  try {
    positionSub = Geolocator.getPositionStream(
      locationSettings: BackgroundLocationManager.buildPlatformLocationSettings(
        inBackgroundService: true,
      ),
    ).listen(
      (pos) => pushPosition(pos),
      onError: (_) {},
    );
  } catch (_) {}

  // Heartbeat fallback every 20 seconds so location stays fresh even when stationary
  heartbeatTimer = Timer.periodic(const Duration(seconds: 20), (_) async {
    try {
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 10),
        ),
      );
      await pushPosition(pos);
    } catch (_) {}
  });
}

/// Writes a background GPS fix directly to Firebase RTDB when authenticated.
Future<void> _writeFirebaseBackgroundLocation(Position pos, int? batteryLevel) async {
  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
    }
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    await FirebaseDatabase.instance.ref('users/$uid/location').set({
      'lat': pos.latitude,
      'lng': pos.longitude,
      'accuracy': pos.accuracy,
      'speed': pos.speed,
      'heading': pos.heading,
      if (batteryLevel != null) 'battery': batteryLevel,
      'isBackground': true,
      'devicePoweredOff': false,
      'updatedAt': DateTime.now().millisecondsSinceEpoch,
    });
  } catch (_) {}
}

/// Posts a background GPS fix to the custom HTTP backend server.
Future<void> _postServerBackgroundLocation(
  String serverUrl,
  String token,
  Position pos,
  int? batteryLevel,
) async {
  final clean = serverUrl.endsWith('/') ? serverUrl.substring(0, serverUrl.length - 1) : serverUrl;
  try {
    await http.post(
      Uri.parse('$clean/api/location'),
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      },
      body: jsonEncode({
        'lat': pos.latitude,
        'lng': pos.longitude,
        'accuracy': pos.accuracy,
        'speed': pos.speed,
        'heading': pos.heading,
        'battery': batteryLevel,
        'isBackground': true,
      }),
    ).timeout(const Duration(seconds: 8));
  } catch (_) {}
}

Future<void> _pushSingleBackgroundFix() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final useFirebase = prefs.getBool(kPrefUseFirebaseOnly) ?? true;
    final serverUrl = prefs.getString(kPrefServerUrl) ?? '';
    final token = prefs.getString(kPrefToken) ?? '';
    if (!useFirebase && (serverUrl.isEmpty || token.isEmpty)) return;

    final pos = await Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.high,
        timeLimit: Duration(seconds: 10),
      ),
    );
    int? batteryLevel;
    try {
      batteryLevel = await Battery().batteryLevel;
    } catch (_) {}

    if (useFirebase) {
      await _writeFirebaseBackgroundLocation(pos, batteryLevel);
    } else {
      await _postServerBackgroundLocation(serverUrl, token, pos, batteryLevel);
    }
  } catch (_) {}
}
