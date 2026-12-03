import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:battery_plus/battery_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/models.dart';
import 'api_service.dart';
import 'background_location_service.dart';
import 'firebase_backend_service.dart';
import 'firebase_vault_storage.dart';
import 'pome_vault.dart';

class AppState extends ChangeNotifier {
  late ApiService _api;
  final FirebaseBackendService firebaseBackend = FirebaseBackendService();
  bool useFirebaseOnly = true;
  final PomeVaultEngine vault = PomeVaultEngine();
  final PomeCloudCipher _cloudCipher = PomeCloudCipher();
  VaultStats? vaultStats;
  bool firebaseStorageConfigured = false;
  String? firebaseBucketName;
  DateTime? lastVaultBackupAt;
  StreamSubscription? _wsEventsSub;
  StreamSubscription<Position>? _fgPositionSub;
  Timer? _fgLocationTimer;

  String serverUrl = _defaultServerUrl();
  UserModel? currentUser;
  String? token;
  bool initializing = true;
  bool loading = false;
  String? errorMessage;

  DesignMode designMode = DesignMode.auto;
  bool backgroundServiceActive = false;

  List<ChatSummary> chats = [];
  final Map<String, List<ChatMessage>> messagesByPartner = {};
  final Map<String, LocationPoint> liveLocations = {};
  final Map<String, bool> typingByUser = {};

  // Superadmin state
  List<UserModel> adminUsers = [];
  List<PairModel> adminPairs = [];

  // Explicit pair consent invites, transparent call state & foreground-only camera request state
  List<PairInviteModel> pendingPairInvites = [];
  ActiveCallState? activeCall;
  CameraSessionState? cameraSession;

  // Time-limited camera consents: [partnerId] -> consent.
  // `myCameraGrants` = consents I (camera owner) gave to my partner.
  // `partnerCameraGrants` = consents my partner gave me (I may auto-connect).
  final Map<String, CameraConsentState> myCameraGrants = {};
  final Map<String, CameraConsentState> partnerCameraGrants = {};
  bool cameraConsentsLoaded = false;

  // Live PCM16 audio frames (camera owner -> requester) and remote lens commands.
  final StreamController<Uint8List> _cameraAudioController =
      StreamController<Uint8List>.broadcast();
  final StreamController<(String, String)> _cameraSwitchController =
      StreamController<(String, String)>.broadcast();
  Stream<Uint8List> get cameraAudioFrames => _cameraAudioController.stream;
  Stream<(String, String)> get cameraSwitchCommands => _cameraSwitchController.stream;

  AppState() {
    _api = ApiService(baseUrl: serverUrl);
  }

  static String _defaultServerUrl() {
    if (kIsWeb) return 'http://127.0.0.1:8080';
    if (Platform.isAndroid) return 'http://10.0.2.2:8080';
    return 'http://127.0.0.1:8080';
  }

  bool get isLoggedIn => currentUser != null && token != null;
  bool get isSuperadmin => currentUser?.isSuperadmin == true;

  /// Apple iOS -> authentic Liquid Glass design; Android -> clean standard Material 3 design.
  /// On Web Demo, defaults to Apple Liquid Glass Love Theme (switchable to Android Oddiy in 1 tap).
  bool get isAppleLiquidGlass {
    switch (designMode) {
      case DesignMode.appleLiquidGlass:
        return true;
      case DesignMode.androidStandard:
        return false;
      case DesignMode.auto:
        if (kIsWeb) return true;
        return Platform.isIOS || Platform.isMacOS;
    }
  }

  LocationPoint? get myLocation =>
      currentUser != null ? liveLocations[currentUser!.id] : null;

  LocationPoint? locationOf(String userId) => liveLocations[userId];

  Future<void> bootstrap() async {
    initializing = true;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedUrl = prefs.getString(kPrefServerUrl);
      if (savedUrl != null && savedUrl.isNotEmpty) {
        serverUrl = savedUrl;
      }
      final savedMode = prefs.getString('pairchat_design_mode');
      if (savedMode == 'apple') designMode = DesignMode.appleLiquidGlass;
      if (savedMode == 'android') designMode = DesignMode.androidStandard;

      final savedBackendMode = prefs.getBool('pairchat_use_firebase_only');
      useFirebaseOnly = savedBackendMode ?? true;

      final savedToken = prefs.getString(kPrefToken);
      _api = ApiService(baseUrl: serverUrl, token: savedToken);

      if (useFirebaseOnly && FirebaseVaultStorage.isNativeFirebaseReady) {
        try {
          final restored = await firebaseBackend.tryRestoreSession();
          if (restored != null) {
            currentUser = restored;
            token = restored.id;
            if (restored.location != null) {
              liveLocations[restored.id] = restored.location!;
            }
            await _postLoginSetup();
          }
        } catch (_) {
          token = null;
          currentUser = null;
        }
      } else if (savedToken != null && savedToken.isNotEmpty) {
        try {
          token = savedToken;
          currentUser = await _api.fetchMe();
          if (currentUser?.location != null) {
            liveLocations[currentUser!.id] = currentUser!.location!;
          }
          await _postLoginSetup();
        } catch (_) {
          token = null;
          currentUser = null;
        }
      }
    } finally {
      initializing = false;
      notifyListeners();
    }
  }

  Future<void> setDesignMode(DesignMode mode) async {
    designMode = mode;
    final prefs = await SharedPreferences.getInstance();
    final key = switch (mode) {
      DesignMode.auto => 'auto',
      DesignMode.appleLiquidGlass => 'apple',
      DesignMode.androidStandard => 'android',
    };
    await prefs.setString('pairchat_design_mode', key);
    notifyListeners();
  }

  static bool _isPrivateHost(String host) {
    final h = host.toLowerCase();
    if (h == 'localhost' || h == '127.0.0.1' || h == '::1' || h == '10.0.2.2') return true;
    if (h.endsWith('.local')) return true;
    if (h.startsWith('10.') || h.startsWith('192.168.')) return true;
    final m = RegExp(r'^172\.(\d{1,2})\.').firstMatch(h);
    if (m != null) {
      final second = int.tryParse(m.group(1)!) ?? 0;
      return second >= 16 && second <= 31;
    }
    return false;
  }

  /// Blocks accidental plaintext connections to public servers.
  /// HTTPS is always allowed; HTTP is allowed only for localhost / LAN / emulator hosts.
  static void validateServerUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || uri.host.isEmpty) {
      throw ApiException('Server manzili noto‘g‘ri');
    }
    if (uri.scheme == 'https') return;
    if (uri.scheme == 'http' && _isPrivateHost(uri.host)) return;
    throw ApiException(
      'Xavfsizlik uchun faqat HTTPS server manziliga ruxsat berilgan '
      '(localhost yoki uy tarmog‘i manzillari bundan mustasno)',
    );
  }

  Future<void> setServerUrl(String url) async {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return;
    validateServerUrl(trimmed);
    serverUrl = trimmed;
    _api.baseUrl = serverUrl;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(kPrefServerUrl, serverUrl);
    notifyListeners();
  }

  Future<void> setUseFirebaseOnly(bool enabled) async {
    useFirebaseOnly = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('pairchat_use_firebase_only', enabled);
    notifyListeners();
  }

  Future<bool> login({
    required String url,
    required String username,
    required String password,
  }) async {
    loading = true;
    errorMessage = null;
    notifyListeners();

    try {
      late String tok;
      late UserModel user;
      if (useFirebaseOnly) {
        final res = await firebaseBackend.login(username, password);
        tok = res.$1;
        user = res.$2;
      } else {
        await setServerUrl(url);
        final res = await _api.login(username, password);
        tok = res.$1;
        user = res.$2;
      }
      token = tok;
      currentUser = user;
      if (user.location != null) {
        liveLocations[user.id] = user.location!;
      }

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(kPrefToken, tok);
      await prefs.setString(kPrefUserId, user.id);

      // Open HomeShell immediately without blocking on slow background/location setup
      loading = false;
      notifyListeners();

      unawaited(_postLoginSetup());
      return true;
    } catch (e) {
      token = null;
      currentUser = null;
      errorMessage = e.toString();
      return false;
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  Future<void> _postLoginSetup() async {
    try {
      await vault.initialize(userId: currentUser?.id);
      vaultStats = await vault.getStats();
    } catch (_) {}
    try {
      await refreshStorageStatus();
    } catch (_) {}
    _listenToWebSocket();
    await refreshChats();
    await refreshCameraConsents();
    await refreshPairInvites();
    if (useFirebaseOnly && currentUser != null) {
      await firebaseBackend.startRealtimeListeners(currentUser!.id);
    } else {
      _api.connectWebSocket();
    }
    if (isSuperadmin) {
      await refreshAdminOverview();
    }
    // Never block login on GPS/background-service startup
    unawaited(startLocationTracking(requestPermissions: false).catchError((_) => false));
  }

  Future<void> refreshStorageStatus() async {
    if (FirebaseVaultStorage.isNativeStorageReady) {
      firebaseStorageConfigured = true;
      firebaseBucketName = FirebaseVaultStorage.nativeBucket;
    }
    if (useFirebaseOnly) {
      notifyListeners();
      return;
    }
    try {
      final res = await _api.fetchStorageStatus();
      final storage = res['storage'] as Map<String, dynamic>?;
      if (storage != null && storage['configured'] == true) {
        firebaseStorageConfigured = true;
        firebaseBucketName = storage['bucket']?.toString();
      }
      final backup = res['vaultBackup'] as Map<String, dynamic>?;
      if (backup != null && backup['updatedAt'] != null) {
        lastVaultBackupAt = DateTime.tryParse(backup['updatedAt'].toString());
      }
      notifyListeners();
    } catch (_) {}
  }

  Future<void> refreshVaultStats() async {
    try {
      if (!vault.isInitialized) await vault.initialize();
      vaultStats = await vault.getStats();
      notifyListeners();
    } catch (_) {}
  }

  void _listenToWebSocket() {
    _wsEventsSub?.cancel();
    final eventStream = useFirebaseOnly ? firebaseBackend.events : _api.events;
    _wsEventsSub = eventStream.listen((event) {
      final type = event['event'];
      if (type == 'message' && event['message'] is Map<String, dynamic>) {
        final msg = ChatMessage.fromJson(event['message'] as Map<String, dynamic>);
        _ingestMessage(msg);
      } else if (type == 'location_update' && event['location'] is Map<String, dynamic>) {
        final loc = LocationPoint.fromJson(event['location'] as Map<String, dynamic>);
        liveLocations[loc.userId] = loc;
        _updatePartnerLocationInLists(loc);
        notifyListeners();
      } else if (type == 'presence') {
        final uid = (event['userId'] ?? '').toString();
        final isOnline = event['online'] == true;
        final lastSeen = DateTime.tryParse((event['lastSeenAt'] ?? '').toString());
        _updateUserPresenceInLists(uid, isOnline, lastSeen);
        notifyListeners();
      } else if (type == 'mood_update') {
        final uid = (event['userId'] ?? '').toString();
        final mood = event['mood']?.toString();
        chats = chats.map((c) {
          if (c.partner.id == uid) {
            return c.copyWith(
              partner: c.partner.copyWith(
                mood: mood,
                clearMood: mood == null || mood.isEmpty,
              ),
            );
          }
          return c;
        }).toList();
        notifyListeners();
      } else if (type == 'pair_invite' && event['invite'] is Map<String, dynamic>) {
        final inv = PairInviteModel.fromJson(event['invite'] as Map<String, dynamic>);
        if (!pendingPairInvites.any((i) => i.id == inv.id)) {
          pendingPairInvites = [inv, ...pendingPairInvites];
          notifyListeners();
        }
      } else if (type == 'pair_invite_response') {
        refreshChats();
        if (isSuperadmin) refreshAdminOverview();
      } else if (type == 'call_invite') {
        activeCall = ActiveCallState(
          callId: (event['callId'] ?? '').toString(),
          partnerId: (event['fromUserId'] ?? '').toString(),
          partnerName: (event['fromName'] ?? 'Sherigingiz').toString(),
          isVideo: event['video'] == true,
          isIncoming: true,
          status: 'ringing',
        );
        notifyListeners();
      } else if (type == 'call_accept') {
        final cid = (event['callId'] ?? '').toString();
        if (activeCall != null && (cid.isEmpty || activeCall!.callId == cid)) {
          activeCall = activeCall!.copyWith(status: 'connected');
          notifyListeners();
        }
      } else if (type == 'call_decline') {
        final cid = (event['callId'] ?? '').toString();
        if (activeCall != null && (cid.isEmpty || activeCall!.callId == cid)) {
          activeCall = activeCall!.copyWith(status: 'declined');
          notifyListeners();
        }
      } else if (type == 'call_end') {
        final cid = (event['callId'] ?? '').toString();
        if (activeCall != null && (cid.isEmpty || activeCall!.callId == cid)) {
          activeCall = activeCall!.copyWith(status: 'ended');
          notifyListeners();
        }
      } else if (type == 'call_frame') {
        final cid = (event['callId'] ?? '').toString();
        final b64 = event['frameBase64']?.toString();
        if (activeCall != null &&
            activeCall!.callId == cid &&
            activeCall!.status == 'connected' &&
            b64 != null &&
            b64.isNotEmpty) {
          try {
            activeCall = activeCall!.copyWith(
              latestPartnerFrameBytes: base64Decode(b64),
              latestPartnerFrameAt: DateTime.now(),
            );
            notifyListeners();
          } catch (_) {}
        }
      } else if (type == 'camera_request') {
        cameraSession = CameraSessionState(
          sessionId: (event['sessionId'] ?? '').toString(),
          partnerId: (event['fromUserId'] ?? '').toString(),
          partnerName: (event['fromName'] ?? 'Sherigingiz').toString(),
          isIncomingRequest: true,
          status: 'pending',
        );
        notifyListeners();
      } else if (type == 'camera_accept') {
        final sid = (event['sessionId'] ?? '').toString();
        if (cameraSession != null && cameraSession!.sessionId == sid) {
          cameraSession = cameraSession!.copyWith(status: 'approved');
          notifyListeners();
        }
      } else if (type == 'camera_auto_connect') {
        final sid = (event['sessionId'] ?? '').toString();
        final targetId = (event['targetId'] ?? '').toString();
        final fromId = (event['fromUserId'] ?? '').toString();
        final fromName = (event['fromName'] ?? 'Sherigingiz').toString();
        final myId = currentUser?.id ?? '';
        final iAmTarget = targetId.isNotEmpty && targetId == myId;
        // SECURITY: Target device must independently verify its own active, unexpired consent
        // before auto-connecting — never blindly trust requester-supplied autoApproved flags.
        if (iAmTarget && myCameraGrants[fromId]?.active != true) {
          cameraSession = CameraSessionState(
            sessionId: sid,
            partnerId: fromId,
            partnerName: fromName,
            isIncomingRequest: true,
            status: 'pending',
          );
          notifyListeners();
          return;
        }
        cameraSession = CameraSessionState(
          sessionId: sid,
          partnerId: fromId,
          partnerName: fromName,
          isIncomingRequest: iAmTarget,
          status: 'approved',
          autoApproved: true,
          consentUntil: myCameraGrants[fromId]?.allowedUntil ??
              DateTime.tryParse((event['allowedUntil'] ?? '').toString()),
        );
        notifyListeners();
      } else if (type == 'camera_consent_updated') {
        final ownerId = (event['ownerId'] ?? '').toString();
        final granteeId = (event['granteeId'] ?? '').toString();
        final myId = currentUser?.id ?? '';
        final raw = event['consent'];
        final consent = raw is Map<String, dynamic>
            ? CameraConsentState.fromJson(
                raw,
                partnerId: ownerId == myId ? granteeId : ownerId,
              )
            : null;
        if (ownerId == myId) {
          if (consent == null) {
            myCameraGrants.remove(granteeId);
          } else {
            myCameraGrants[granteeId] = consent;
          }
        } else if (granteeId == myId) {
          if (consent == null) {
            partnerCameraGrants.remove(ownerId);
          } else {
            partnerCameraGrants[ownerId] = consent;
          }
        }
        notifyListeners();
      } else if (type == 'camera_frame') {
        final sid = (event['sessionId'] ?? '').toString();
        final b64 = event['frameBase64']?.toString();
        if (cameraSession != null &&
            !cameraSession!.isIncomingRequest &&
            cameraSession!.sessionId == sid &&
            cameraSession!.status == 'approved' &&
            b64 != null &&
            b64.isNotEmpty) {
          try {
            cameraSession = cameraSession!.copyWith(
              latestFrameBytes: base64Decode(b64),
              latestFrameAt: DateTime.now(),
            );
            notifyListeners();
          } catch (_) {}
        }
      } else if (type == 'camera_decline') {
        final sid = (event['sessionId'] ?? '').toString();
        if (cameraSession != null && cameraSession!.sessionId == sid) {
          cameraSession = cameraSession!.copyWith(status: 'declined');
          notifyListeners();
        }
      } else if (type == 'camera_stop') {
        final sid = (event['sessionId'] ?? '').toString();
        if (cameraSession != null && cameraSession!.sessionId == sid) {
          cameraSession = cameraSession!.copyWith(
            status: 'stopped',
            stopReason: (event['reason'] ?? 'user_stopped').toString(),
          );
          notifyListeners();
        }
      } else if (type == 'camera_audio') {
        final sid = (event['sessionId'] ?? '').toString();
        final b64 = event['audioBase64']?.toString();
        if (b64 != null &&
            b64.isNotEmpty &&
            cameraSession != null &&
            cameraSession!.sessionId == sid &&
            cameraSession!.status == 'approved' &&
            !cameraSession!.isIncomingRequest) {
          try {
            _cameraAudioController.add(base64Decode(b64));
          } catch (_) {}
        }
      } else if (type == 'camera_switch') {
        final sid = (event['sessionId'] ?? '').toString();
        final lens = event['lens'] == 'back' ? 'back' : 'front';
        if (cameraSession != null && cameraSession!.sessionId == sid) {
          _cameraSwitchController.add((sid, lens));
        }
      } else if (type == 'typing') {
        final uid = (event['userId'] ?? '').toString();
        typingByUser[uid] = event['isTyping'] == true;
        notifyListeners();
      } else if (type == 'messages_read') {
        final readerId = (event['readerId'] ?? '').toString();
        final ids = (event['messageIds'] as List<dynamic>? ?? []).map((e) => e.toString()).toSet();
        final list = messagesByPartner[readerId];
        if (list != null) {
          final now = DateTime.now();
          messagesByPartner[readerId] = list
              .map((m) => ids.contains(m.id) ? m.copyWith(readAt: now) : m)
              .toList();
          notifyListeners();
        }
      }
    });
  }

  void _ingestMessage(ChatMessage msg) {
    if (currentUser == null) return;
    final partnerId = msg.senderId == currentUser!.id ? msg.receiverId : msg.senderId;
    final list = List<ChatMessage>.from(messagesByPartner[partnerId] ?? const []);
    final isNew = !list.any((m) => m.id == msg.id);
    if (!isNew) return;

    list.add(msg);
    list.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    messagesByPartner[partnerId] = list;
    // Automatically encode & save every message into single encrypted .pomev vault!
    if (vault.isInitialized) {
      vault.putMessageJson(msg.id, partnerId, msg.toJson()).then((_) => refreshVaultStats()).catchError((_) {});
    }
    if (msg.isHeartbeat && msg.senderId != currentUser!.id) {
      HapticFeedback.heavyImpact();
    }

    final idx = chats.indexWhere((c) => c.partner.id == partnerId);
    if (idx != -1) {
      final current = chats[idx];
      final incUnread =
          (msg.senderId == partnerId && msg.readAt == null) ? current.unreadCount + 1 : current.unreadCount;
      final latest = (current.lastMessage == null || !msg.createdAt.isBefore(current.lastMessage!.createdAt))
          ? msg
          : current.lastMessage;
      chats[idx] = current.copyWith(lastMessage: latest, unreadCount: incUnread);
      final updated = chats.removeAt(idx);
      chats.insert(0, updated);
    } else {
      refreshChats();
    }
    notifyListeners();
  }

  void _updatePartnerLocationInLists(LocationPoint loc) {
    chats = chats.map((c) {
      if (c.partner.id == loc.userId) {
        return c.copyWith(partner: c.partner.copyWith(location: loc));
      }
      return c;
    }).toList();

    adminUsers = adminUsers.map((u) {
      if (u.id == loc.userId) return u.copyWith(location: loc);
      return u;
    }).toList();
  }

  void _updateUserPresenceInLists(String uid, bool online, DateTime? lastSeen) {
    chats = chats.map((c) {
      if (c.partner.id == uid) {
        return c.copyWith(
          partner: c.partner.copyWith(online: online, lastSeenAt: lastSeen),
        );
      }
      return c;
    }).toList();

    adminUsers = adminUsers.map((u) {
      if (u.id == uid) return u.copyWith(online: online, lastSeenAt: lastSeen);
      return u;
    }).toList();
  }

  Future<bool> startLocationTracking({bool requestPermissions = true}) async {
    if (currentUser == null || token == null) return false;

    if (requestPermissions) {
      final granted = await BackgroundLocationManager.requestAlwaysLocationPermissions();
      if (!granted) return false;
    } else {
      // On Android 14+, starting a location foreground service without granted permission
      // throws SecurityException — only start background service if permission is already granted.
      try {
        final perm = await Geolocator.checkPermission();
        if (perm != LocationPermission.always && perm != LocationPermission.whileInUse) {
          return false;
        }
      } catch (_) {
        return false;
      }
    }

    // Start persistent OS background service (stops ONLY on full phone shutdown)
    final startedBg = await BackgroundLocationManager.startPersistentTracking(
      serverUrl: serverUrl,
      token: token!,
      userId: currentUser!.id,
    );
    backgroundServiceActive = startedBg || await BackgroundLocationManager.isServiceRunning();

    // Foreground immediate stream for crisp live UI updates
    if (!isLoggedIn) return false;
    _fgPositionSub?.cancel();
    _fgLocationTimer?.cancel();
    try {
      final perm = await Geolocator.checkPermission();
      if (!isLoggedIn) return false;
      if (perm == LocationPermission.always || perm == LocationPermission.whileInUse) {
        _fgPositionSub = Geolocator.getPositionStream(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            distanceFilter: 5,
          ),
        ).listen((pos) => _pushForegroundPosition(pos), onError: (_) {});

        // Push initial fix immediately
        final first = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: Duration(seconds: 8),
          ),
        );
        await _pushForegroundPosition(first);
      }
    } catch (_) {}

    notifyListeners();
    return backgroundServiceActive;
  }

  Future<void> _pushForegroundPosition(Position pos) async {
    if (!isLoggedIn) return;
    int? batteryLevel;
    try {
      batteryLevel = await Battery().batteryLevel;
    } catch (_) {}

    try {
      final loc = useFirebaseOnly
          ? await firebaseBackend.sendLocation(
              lat: pos.latitude,
              lng: pos.longitude,
              accuracy: pos.accuracy,
              speed: pos.speed,
              heading: pos.heading,
              battery: batteryLevel,
              isBackground: false,
            )
          : await _api.sendLocation(
              lat: pos.latitude,
              lng: pos.longitude,
              accuracy: pos.accuracy,
              speed: pos.speed,
              heading: pos.heading,
              battery: batteryLevel,
              isBackground: false,
            );
      liveLocations[currentUser!.id] = loc;
      notifyListeners();
    } catch (_) {}
  }

  /// Sends a simulated or manual coordinate fix (helpful on desktop/simulators without GPS hardware).
  Future<void> sendManualLocation(double lat, double lng) async {
    if (!isLoggedIn) return;
    final loc = useFirebaseOnly
        ? await firebaseBackend.sendLocation(
            lat: lat,
            lng: lng,
            accuracy: 5,
            speed: 0,
            battery: 100,
            isBackground: false,
          )
        : await _api.sendLocation(
            lat: lat,
            lng: lng,
            accuracy: 5,
            speed: 0,
            battery: 100,
            isBackground: false,
          );
    liveLocations[currentUser!.id] = loc;
    notifyListeners();
  }

  Future<void> refreshChats() async {
    if (!isLoggedIn) return;
    try {
      chats = useFirebaseOnly ? await firebaseBackend.fetchChats() : await _api.fetchChats();
      for (final c in chats) {
        if (c.partner.location != null) {
          liveLocations[c.partner.id] = c.partner.location!;
        }
      }
      notifyListeners();
    } catch (_) {}
  }

  Future<void> refreshCameraConsents() async {
    if (!isLoggedIn) return;
    try {
      final rows = useFirebaseOnly
          ? await firebaseBackend.fetchCameraConsents()
          : await _api.fetchCameraConsents();
      myCameraGrants.clear();
      partnerCameraGrants.clear();
      for (final (partnerId, mine, partner) in rows) {
        if (mine != null) myCameraGrants[partnerId] = mine;
        if (partner != null) partnerCameraGrants[partnerId] = partner;
      }
    } catch (_) {}
    cameraConsentsLoaded = true;
    notifyListeners();
  }

  Future<CameraConsentState> grantCameraConsent(String partnerId, {int days = 365}) async {
    final consent = useFirebaseOnly
        ? await firebaseBackend.grantCameraConsent(partnerId, days: days)
        : await _api.grantCameraConsent(partnerId, days: days);
    myCameraGrants[partnerId] = consent;
    notifyListeners();
    return consent;
  }

  Future<void> revokeCameraConsent(String partnerId) async {
    if (useFirebaseOnly) {
      await firebaseBackend.revokeCameraConsent(partnerId);
    } else {
      await _api.revokeCameraConsent(partnerId);
    }
    myCameraGrants.remove(partnerId);
    notifyListeners();
  }

  Future<void> loadConversation(String partnerId) async {
    if (!isLoggedIn) return;
    // Step 1: Ultra-fast instant load from single encrypted .pomev vault (< 2ms!)
    if (vault.isInitialized) {
      try {
        final cached = await vault.loadMessagesForPartner(partnerId);
        if (cached.isNotEmpty) {
          messagesByPartner[partnerId] = cached.map(ChatMessage.fromJson).toList();
          notifyListeners();
        }
      } catch (_) {}
    }

    // Step 2: Sync latest from server and merge with cached/in-flight messages
    try {
      final (partner, msgs) = useFirebaseOnly
          ? await firebaseBackend.fetchMessages(partnerId)
          : await _api.fetchMessages(partnerId);
      final mergedMap = <String, ChatMessage>{};
      for (final existing in messagesByPartner[partnerId] ?? const <ChatMessage>[]) {
        mergedMap[existing.id] = existing;
      }
      for (final incoming in msgs) {
        mergedMap[incoming.id] = incoming;
      }
      final merged = mergedMap.values.toList()..sort((a, b) => a.createdAt.compareTo(b.createdAt));
      messagesByPartner[partnerId] = merged;
      if (partner?.location != null) {
        liveLocations[partner!.id] = partner.location!;
      }
      if (vault.isInitialized && msgs.isNotEmpty) {
        await vault.putMessagesBatch(partnerId, msgs.map((m) => m.toJson()).toList());
        vaultStats = await vault.getStats();
      }
      await markConversationRead(partnerId);
      notifyListeners();
    } catch (_) {
      // Keep offline cached .pomev messages visible when server is unreachable
    }
  }

  /// Sends a permanent photo:
  /// 1. Encrypts photo bytes with POMEB1 pair cipher BEFORE upload
  /// 2. Uploads encrypted `.pomeb` blob directly to Firebase Storage (native SDK or backend adapter)
  /// 3. Locks original photo inside single local `pome_vault.pomev` file
  Future<void> sendPermanentImage(String partnerId, Uint8List imageBytes) async {
    final myId = currentUser?.id ?? '';
    final encryptedBlob = await _cloudCipher.encryptForPair(
      imageBytes,
      userAId: myId,
      userBId: partnerId,
    );
    final pairKey = ([myId, partnerId]..sort()).join('_');
    final clientMediaId = 'med_${DateTime.now().millisecondsSinceEpoch}';

    String? nativeFirebasePath;
    if (FirebaseVaultStorage.isNativeStorageReady) {
      nativeFirebasePath = await FirebaseVaultStorage.uploadEncryptedMediaBlob(
        pairKey: pairKey,
        mediaId: clientMediaId,
        encryptedBlob: encryptedBlob,
      );
    }
    if (useFirebaseOnly && nativeFirebasePath == null) {
      throw ApiException('Firebase Storage sozlanmagan — rasm yuklab bo‘lmadi');
    }

    final msg = useFirebaseOnly
        ? await firebaseBackend.sendMessage(
            partnerId,
            type: 'image',
            text: '📷 Rasm',
            mediaId: clientMediaId,
            firebasePath: nativeFirebasePath,
          )
        : await _api.uploadPermanentMedia(
            partnerId: partnerId,
            kind: 'image',
            bytes: nativeFirebasePath == null ? encryptedBlob : null,
            firebasePath: nativeFirebasePath,
            mediaId: nativeFirebasePath != null ? clientMediaId : null,
            size: encryptedBlob.length,
            mimeType: 'application/octet-stream',
          );
    if (vault.isInitialized && msg.mediaId != null) {
      await vault.putImageBytes(msg.mediaId!, partnerId, imageBytes);
    }
    _ingestMessage(msg);
  }

  /// Sends a permanent voice note encrypted with POMEB1 into Firebase Storage + local `.pomev`.
  Future<void> sendPermanentVoice(String partnerId, Uint8List audioBytes, int durationSec) async {
    final myId = currentUser?.id ?? '';
    final encryptedBlob = await _cloudCipher.encryptForPair(
      audioBytes,
      userAId: myId,
      userBId: partnerId,
    );
    final pairKey = ([myId, partnerId]..sort()).join('_');
    final clientMediaId = 'med_${DateTime.now().millisecondsSinceEpoch}';

    String? nativeFirebasePath;
    if (FirebaseVaultStorage.isNativeStorageReady) {
      nativeFirebasePath = await FirebaseVaultStorage.uploadEncryptedMediaBlob(
        pairKey: pairKey,
        mediaId: clientMediaId,
        encryptedBlob: encryptedBlob,
      );
    }
    if (useFirebaseOnly && nativeFirebasePath == null) {
      throw ApiException('Firebase Storage sozlanmagan — ovozli xabar yuklab bo‘lmadi');
    }

    final msg = useFirebaseOnly
        ? await firebaseBackend.sendMessage(
            partnerId,
            type: 'audio',
            text: '🎤 Ovozli xabar',
            mediaId: clientMediaId,
            firebasePath: nativeFirebasePath,
            durationSec: durationSec,
          )
        : await _api.uploadPermanentMedia(
            partnerId: partnerId,
            kind: 'audio',
            bytes: nativeFirebasePath == null ? encryptedBlob : null,
            firebasePath: nativeFirebasePath,
            mediaId: nativeFirebasePath != null ? clientMediaId : null,
            size: encryptedBlob.length,
            mimeType: 'application/octet-stream',
            durationSec: durationSec,
          );
    if (vault.isInitialized && msg.mediaId != null) {
      await vault.putAudioBytes(msg.mediaId!, partnerId, audioBytes);
    }
    _ingestMessage(msg);
  }

  /// Sends a romantic "Seni sog‘indim ❤️" heartbeat message with haptic feedback.
  Future<void> sendHeartbeat(String partnerId) async {
    HapticFeedback.heavyImpact();
    final msg = useFirebaseOnly
        ? await firebaseBackend.sendMessage(
            partnerId,
            type: 'heartbeat',
            text: '❤️ Seni sog‘indim!',
          )
        : await _api.sendMessage(
            partnerId,
            type: 'heartbeat',
            text: '❤️ Seni sog‘indim!',
          );
    _ingestMessage(msg);
  }

  /// Decodes photo or voice bytes straight into RAM from `.pomev` vault (or downloads encrypted
  /// `.pomeb` from Firebase Storage, decrypts in RAM, and saves inside `.pomev`!).
  /// Never saves plaintext media files on device storage!
  Future<Uint8List?> loadDecryptedMediaBytes({
    required String partnerId,
    required String mediaId,
    required bool isAudio,
  }) async {
    if (vault.isInitialized) {
      final cached = isAudio
          ? await vault.getAudioBytes(mediaId)
          : await vault.getImageBytes(mediaId);
      if (cached != null) {
        vaultStats = await vault.getStats();
        return cached;
      }
    }

    Uint8List? encryptedOrRaw;
    if (useFirebaseOnly) {
      final path = await firebaseBackend.fetchMediaFirebasePath(partnerId, mediaId);
      if (path != null && FirebaseVaultStorage.isNativeFirebaseReady) {
        encryptedOrRaw = await FirebaseVaultStorage.downloadEncryptedBlob(path);
      }
    } else {
      final record = await _api.fetchMediaRecord(mediaId);
      encryptedOrRaw = record.bytes;
      if (encryptedOrRaw == null &&
          record.firebasePath != null &&
          FirebaseVaultStorage.isNativeFirebaseReady) {
        encryptedOrRaw = await FirebaseVaultStorage.downloadEncryptedBlob(record.firebasePath!);
      }
    }
    if (encryptedOrRaw == null) return null;

    final myId = currentUser?.id ?? '';
    final plain = await _cloudCipher.decryptForPair(
      encryptedOrRaw,
      userAId: myId,
      userBId: partnerId,
    );

    if (vault.isInitialized) {
      if (isAudio) {
        await vault.putAudioBytes(mediaId, partnerId, plain);
      } else {
        await vault.putImageBytes(mediaId, partnerId, plain);
      }
      vaultStats = await vault.getStats();
      notifyListeners();
    }
    return plain;
  }

  /// Uploads the entire single encrypted `pome_vault.pomev` file to Firebase Storage.
  Future<String> backupVaultToFirebase() async {
    if (!vault.isInitialized) await vault.initialize();
    final file = File(vault.vaultPath);
    if (!await file.exists()) {
      throw ApiException('Zaxiralash uchun .pomev fayl hali yaratilmagan');
    }

    if (FirebaseVaultStorage.isNativeFirebaseReady && currentUser != null) {
      final path = await FirebaseVaultStorage.uploadVaultFile(
        userId: currentUser!.id,
        vaultFile: file,
      );
      if (path != null) {
        lastVaultBackupAt = DateTime.now();
        notifyListeners();
        return 'Firebase Storage ga yuklandi ($path)';
      }
    }

    if (useFirebaseOnly) {
      throw ApiException('Firebase Storage sozlanmagan yoki yuklash muvaffaqiyatsiz');
    }

    final bytes = await file.readAsBytes();
    final res = await _api.uploadVaultBackup(bytes);
    lastVaultBackupAt = DateTime.now();
    await refreshStorageStatus();
    return res['storageBackend'] == 'firebase_storage'
        ? 'Firebase Storage ga yuklandi (${res['firebasePath']})'
        : 'Serverga zaxiralandi (Firebase kaliti qo‘shilgach bulutga o‘tadi)';
  }

  /// Restores the single encrypted `pome_vault.pomev` file from Firebase Storage.
  Future<void> restoreVaultFromFirebase() async {
    if (kIsWeb) {
      throw ApiException('Web brauzerda .pomev fayl tiklash qo‘llab-quvvatlanmaydi');
    }
    if (!vault.isInitialized) await vault.initialize(userId: currentUser?.id);
    Uint8List? bytes;
    if (FirebaseVaultStorage.isNativeStorageReady && currentUser != null) {
      try {
        bytes = await FirebaseVaultStorage.downloadVaultFile(currentUser!.id);
      } catch (_) {
        bytes = null;
      }
    }
    if (!useFirebaseOnly) {
      bytes ??= await _api.downloadVaultBackup();
    }
    if (bytes == null || bytes.isEmpty) {
      throw ApiException('Firebase Storage da .pomev zaxira topilmadi');
    }
    // Reject truncated or non-POMEV1 backups BEFORE probing (probe initializes empty if < 32B)
    const pomeMagic = [0x50, 0x4F, 0x4D, 0x45, 0x56, 0x31]; // POMEV1
    final validMagic = bytes.length >= 32 &&
        List.generate(pomeMagic.length, (i) => bytes![i] == pomeMagic[i]).every((ok) => ok);
    if (!validMagic) {
      throw ApiException('Zaxira fayli shikastlangan yoki POMEV1 formatida emas');
    }
    // Validate backup in a temporary file BEFORE overwriting the live vault
    final liveFile = File(vault.vaultPath);
    final tempFile = File('${vault.vaultPath}.restore.tmp');
    await tempFile.writeAsBytes(bytes, flush: true);
    try {
      final probe = PomeVaultEngine();
      await probe.initialize(customFile: tempFile);
    } catch (e) {
      if (await tempFile.exists()) await tempFile.delete();
      throw ApiException('Zaxira faylini ochib bo‘lmadi (boshqa qurilma kaliti yoki shikastlangan fayl)');
    }
    await tempFile.rename(liveFile.path);
    await vault.initialize(customFile: liveFile, userId: currentUser?.id);
    vaultStats = await vault.getStats();
    notifyListeners();
  }

  Future<void> updateMyMood(String? mood) async {
    final updated = useFirebaseOnly
        ? await firebaseBackend.updateMood(mood)
        : await _api.updateMood(mood);
    currentUser = updated;
    notifyListeners();
  }

  Future<void> markConversationRead(String partnerId) async {
    try {
      if (useFirebaseOnly) {
        await firebaseBackend.markRead(partnerId);
      } else {
        await _api.markRead(partnerId);
      }
      final idx = chats.indexWhere((c) => c.partner.id == partnerId);
      if (idx != -1 && chats[idx].unreadCount > 0) {
        chats[idx] = chats[idx].copyWith(unreadCount: 0);
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> sendTextMessage(
    String partnerId,
    String text, {
    String effect = 'love',
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    final msg = useFirebaseOnly
        ? await firebaseBackend.sendMessage(partnerId, text: trimmed, effect: effect)
        : await _api.sendMessage(partnerId, text: trimmed, effect: effect);
    _ingestMessage(msg);
  }

  Future<void> sendLocationMessage(String partnerId) async {
    var loc = myLocation;
    if (loc == null) {
      try {
        final pos = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: Duration(seconds: 8),
          ),
        );
        await _pushForegroundPosition(pos);
        loc = myLocation;
      } catch (_) {}
    }
    if (loc == null) {
      throw ApiException('Joriy GPS lokatsiya aniqlanmadi. Lokatsiya ruxsatini yoqing.');
    }
    final text = 'Joriy lokatsiyam (${loc.lat.toStringAsFixed(5)}, ${loc.lng.toStringAsFixed(5)})';
    final msg = useFirebaseOnly
        ? await firebaseBackend.sendMessage(
            partnerId,
            type: 'location',
            text: text,
            lat: loc.lat,
            lng: loc.lng,
          )
        : await _api.sendMessage(
            partnerId,
            type: 'location',
            text: text,
            lat: loc.lat,
            lng: loc.lng,
          );
    _ingestMessage(msg);
  }

  Future<void> refreshPartnerLocation(String partnerId) async {
    try {
      final loc = useFirebaseOnly
          ? await firebaseBackend.fetchPartnerLocation(partnerId)
          : await _api.fetchPartnerLocation(partnerId);
      if (loc != null) {
        liveLocations[partnerId] = loc;
        _updatePartnerLocationInLists(loc);
        notifyListeners();
      }
    } catch (_) {}
  }

  void setTyping(String partnerId, bool isTyping) {
    if (useFirebaseOnly) {
      firebaseBackend.sendTyping(partnerId, isTyping);
    } else {
      _api.sendTyping(partnerId, isTyping);
    }
  }

  // ==================== SUPERADMIN ACTIONS ====================

  Future<void> refreshAdminOverview() async {
    if (!isSuperadmin) return;
    final (users, pairs) = useFirebaseOnly
        ? await firebaseBackend.fetchAdminOverview()
        : await _api.fetchAdminOverview();
    adminUsers = users;
    adminPairs = pairs;
    for (final u in users) {
      if (u.location != null) {
        liveLocations[u.id] = u.location!;
      }
    }
    notifyListeners();
  }

  Future<void> adminCreateUser({
    required String username,
    required String displayName,
    required String password,
    String? avatarColor,
    String? partnerId,
    String? pairLabel,
  }) async {
    if (useFirebaseOnly) {
      await firebaseBackend.createUser(
        username: username,
        displayName: displayName,
        password: password,
        avatarColor: avatarColor,
        partnerId: partnerId,
        pairLabel: pairLabel,
      );
    } else {
      await _api.createUser(
        username: username,
        displayName: displayName,
        password: password,
        avatarColor: avatarColor,
        partnerId: partnerId,
        pairLabel: pairLabel,
      );
    }
    await refreshAdminOverview();
    await refreshChats();
  }

  Future<void> adminUpdateUser(
    String userId, {
    String? displayName,
    String? password,
    bool? active,
  }) async {
    if (useFirebaseOnly) {
      if (password != null && password.isNotEmpty) {
        throw ApiException(
          'Firebase rejimida boshqa foydalanuvchi parolini faqat Firebase Console orqali o‘zgartirish mumkin',
        );
      }
      await firebaseBackend.updateUser(
        userId,
        displayName: displayName,
        active: active,
      );
    } else {
      await _api.updateUser(
        userId,
        displayName: displayName,
        password: password,
        active: active,
      );
    }
    await refreshAdminOverview();
    await refreshChats();
  }

  Future<void> adminDeleteUser(String userId) async {
    if (useFirebaseOnly) {
      await firebaseBackend.deleteUser(userId);
    } else {
      await _api.deleteUser(userId);
    }
    await refreshAdminOverview();
    await refreshChats();
  }

  Future<void> adminCreatePair(String userAId, String userBId, {String label = ''}) async {
    if (useFirebaseOnly) {
      await firebaseBackend.createPair(userAId, userBId, label: label);
    } else {
      await _api.createPair(userAId, userBId, label: label);
    }
    await refreshAdminOverview();
    await refreshChats();
  }

  Future<void> adminDeletePair(String pairId) async {
    if (useFirebaseOnly) {
      await firebaseBackend.deletePair(pairId);
    } else {
      await _api.deletePair(pairId);
    }
    await refreshAdminOverview();
    await refreshChats();
  }

  Future<void> refreshPairInvites() async {
    if (!isLoggedIn || useFirebaseOnly) return;
    try {
      pendingPairInvites = await _api.fetchPairInvites();
      notifyListeners();
    } catch (_) {}
  }

  Future<void> sendPairInvite(String targetUserId, {String label = ''}) async {
    if (useFirebaseOnly) {
      throw ApiException('Firebase rejimida juftliklar Superadmin orqali bog‘lanadi');
    }
    await _api.sendPairInvite(targetUserId, label: label);
  }

  Future<void> respondToPairInvite(String inviteId, {required bool accept}) async {
    if (useFirebaseOnly) return;
    await _api.respondToPairInvite(inviteId, accept: accept);
    pendingPairInvites = pendingPairInvites.where((i) => i.id != inviteId).toList();
    await refreshChats();
    notifyListeners();
  }

  void startCall(String partnerId, {required String callId, required bool video}) {
    final partner = chats.where((c) => c.partner.id == partnerId).firstOrNull?.partner;
    activeCall = ActiveCallState(
      callId: callId,
      partnerId: partnerId,
      partnerName: partner?.displayName ?? 'Sherigingiz',
      isVideo: video,
      isIncoming: false,
      status: 'ringing',
    );
    if (!useFirebaseOnly) {
      _api.sendWsEvent({
        'event': 'call_invite',
        'partnerId': partnerId,
        'callId': callId,
        'video': video,
      });
    }
    notifyListeners();
  }

  void acceptIncomingCall({
    required String partnerId,
    required String callId,
    required bool video,
  }) {
    if (activeCall != null) {
      activeCall = activeCall!.copyWith(status: 'connected');
    }
    if (!useFirebaseOnly) {
      _api.sendWsEvent({
        'event': 'call_accept',
        'partnerId': partnerId,
        'callId': callId,
        'video': video,
      });
    }
    notifyListeners();
  }

  void declineIncomingCall({required String partnerId, required String callId}) {
    if (useFirebaseOnly) {
      unawaited(
        firebaseBackend.endOrDeclineCall(
          callId: callId,
          partnerId: partnerId,
          status: 'declined',
        ),
      );
    } else {
      _api.sendWsEvent({
        'event': 'call_decline',
        'partnerId': partnerId,
        'callId': callId,
      });
    }
    activeCall = null;
    notifyListeners();
  }

  void endActiveCall({required String partnerId, required String callId}) {
    if (useFirebaseOnly) {
      unawaited(
        firebaseBackend.endOrDeclineCall(
          callId: callId,
          partnerId: partnerId,
          status: 'ended',
        ),
      );
    } else {
      _api.sendWsEvent({
        'event': 'call_end',
        'partnerId': partnerId,
        'callId': callId,
      });
    }
    activeCall = null;
    notifyListeners();
  }

  void clearActiveCall() {
    activeCall = null;
    notifyListeners();
  }

  /// Streams a foreground-only camera JPEG frame to the partner during an active video call.
  /// Frames are relayed ONLY while the call is connected and video is enabled.
  void sendCallFrame({
    required String partnerId,
    required String callId,
    required Uint8List jpegBytes,
  }) {
    final call = activeCall;
    if (call == null || call.callId != callId || call.status != 'connected' || !call.isVideo) {
      return;
    }
    if (jpegBytes.isEmpty || jpegBytes.length > 900000) return;
    if (!useFirebaseOnly) {
      _api.sendWsEvent({
        'event': 'call_frame',
        'partnerId': partnerId,
        'callId': callId,
        'frameBase64': base64Encode(jpegBytes),
      });
    }
  }

  // ==================== FOREGROUND-ONLY CONSENT CAMERA REQUEST ====================

  /// Sends a camera open request to partner. Partner's camera NEVER activates automatically;
  /// partner MUST explicitly tap "Ruxsat berish" in foreground first.
  void requestPartnerCamera(String partnerId, {required String sessionId}) {
    final partner = chats.where((c) => c.partner.id == partnerId).firstOrNull?.partner;
    final hasActiveConsent = partnerCameraGrants[partnerId]?.active == true;
    cameraSession = CameraSessionState(
      sessionId: sessionId,
      partnerId: partnerId,
      partnerName: partner?.displayName ?? 'Sherigingiz',
      isIncomingRequest: false,
      status: hasActiveConsent ? 'approved' : 'pending',
      autoApproved: hasActiveConsent,
    );
    if (useFirebaseOnly && currentUser != null) {
      unawaited(
        firebaseBackend.requestCameraSession(
          sessionId: sessionId,
          myUserId: currentUser!.id,
          myDisplayName: currentUser!.displayName,
          partnerId: partnerId,
          autoApproved: hasActiveConsent,
        ),
      );
    } else {
      _api.sendWsEvent({
        'event': 'camera_request',
        'partnerId': partnerId,
        'sessionId': sessionId,
      });
    }
    notifyListeners();
  }

  /// Called ONLY after the target user explicitly taps "Ruxsat berish" in the foreground UI.
  void approveCameraRequest({
    required String partnerId,
    required String sessionId,
  }) {
    if (cameraSession != null && cameraSession!.sessionId == sessionId) {
      cameraSession = cameraSession!.copyWith(status: 'approved');
    } else {
      final partner = chats.where((c) => c.partner.id == partnerId).firstOrNull?.partner;
      cameraSession = CameraSessionState(
        sessionId: sessionId,
        partnerId: partnerId,
        partnerName: partner?.displayName ?? 'Sherigingiz',
        isIncomingRequest: true,
        status: 'approved',
      );
    }
    if (useFirebaseOnly) {
      unawaited(firebaseBackend.updateCameraSession(sessionId, {'status': 'approved'}));
    } else {
      _api.sendWsEvent({
        'event': 'camera_accept',
        'partnerId': partnerId,
        'sessionId': sessionId,
      });
    }
    notifyListeners();
  }

  void declineCameraRequest({
    required String partnerId,
    required String sessionId,
  }) {
    if (useFirebaseOnly) {
      unawaited(firebaseBackend.updateCameraSession(sessionId, {'status': 'declined'}));
    } else {
      _api.sendWsEvent({
        'event': 'camera_decline',
        'partnerId': partnerId,
        'sessionId': sessionId,
      });
    }
    if (cameraSession?.sessionId == sessionId) {
      cameraSession = null;
    }
    notifyListeners();
  }

  int _fbCameraSeq = 0;

  /// Sends a foreground camera JPEG frame ONLY when this session is explicitly approved.
  void sendCameraFrame({
    required String sessionId,
    required Uint8List jpegBytes,
  }) {
    final session = cameraSession;
    if (session == null ||
        session.sessionId != sessionId ||
        session.status != 'approved' ||
        !session.isIncomingRequest) {
      return;
    }
    final b64 = base64Encode(jpegBytes);
    if (useFirebaseOnly) {
      unawaited(
        firebaseBackend.updateCameraSession(sessionId, {
          'frameBase64': b64,
          'frameSeq': ++_fbCameraSeq,
        }),
      );
    } else {
      _api.sendWsEvent({
        'event': 'camera_frame',
        'sessionId': sessionId,
        'frameBase64': b64,
      });
    }
  }

  /// Streams foreground-only PCM16 microphone chunks from the consenting
  /// camera owner to the requester. Nothing is persisted to disk.
  void sendCameraAudio({
    required String sessionId,
    required Uint8List pcmBytes,
  }) {
    final session = cameraSession;
    if (session == null ||
        session.sessionId != sessionId ||
        session.status != 'approved' ||
        !session.isIncomingRequest) {
      return;
    }
    if (pcmBytes.isEmpty || pcmBytes.length > 12000) return;
    final b64 = base64Encode(pcmBytes);
    if (useFirebaseOnly) {
      unawaited(
        firebaseBackend.updateCameraSession(sessionId, {
          'audioBase64': b64,
          'audioSeq': ++_fbCameraSeq,
        }),
      );
    } else {
      _api.sendWsEvent({
        'event': 'camera_audio',
        'sessionId': sessionId,
        'audioBase64': b64,
      });
    }
  }

  /// Requester asks the consenting camera owner to switch front/back lens.
  /// The owner's screen always shows the live preview and can stop instantly.
  void sendCameraSwitch({
    required String partnerId,
    required String sessionId,
    required String lens,
  }) {
    final session = cameraSession;
    if (session == null ||
        session.sessionId != sessionId ||
        session.status != 'approved') {
      return;
    }
    final cleanLens = lens == 'back' ? 'back' : 'front';
    if (useFirebaseOnly) {
      unawaited(
        firebaseBackend.updateCameraSession(sessionId, {
          'requestedLens': cleanLens,
          'lensSeq': ++_fbCameraSeq,
        }),
      );
    } else {
      _api.sendWsEvent({
        'event': 'camera_switch',
        'partnerId': partnerId,
        'sessionId': sessionId,
        'lens': cleanLens,
      });
    }
  }

  void stopCameraSession({
    required String partnerId,
    required String sessionId,
    String reason = 'user_stopped',
  }) {
    if (useFirebaseOnly) {
      unawaited(
        firebaseBackend.updateCameraSession(sessionId, {
          'status': 'stopped',
          'stopReason': reason,
        }),
      );
    } else {
      _api.sendWsEvent({
        'event': 'camera_stop',
        'partnerId': partnerId,
        'sessionId': sessionId,
        'reason': reason,
      });
    }
    if (cameraSession?.sessionId == sessionId) {
      cameraSession = null;
    }
    notifyListeners();
  }

  void clearCameraSession() {
    cameraSession = null;
    notifyListeners();
  }

  Future<void> changeMyPassword(String currentPassword, String newPassword) async {
    if (useFirebaseOnly) {
      await firebaseBackend.changePassword(currentPassword, newPassword);
    } else {
      await _api.changePassword(currentPassword, newPassword);
    }
  }

  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) {
      super.notifyListeners();
    }
  }

  Future<void> logout() async {
    _fgPositionSub?.cancel();
    _fgLocationTimer?.cancel();
    _wsEventsSub?.cancel();
    try {
      await BackgroundLocationManager.stopTrackingOnLogout();
    } catch (_) {}
    try {
      if (useFirebaseOnly) {
        await firebaseBackend.logout();
      } else {
        await _api.logout();
      }
    } catch (_) {}

    try {
      await vault.reset();
    } catch (_) {}

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(kPrefToken);
      await prefs.remove(kPrefUserId);
    } catch (_) {}

    token = null;
    currentUser = null;
    backgroundServiceActive = false;
    chats = [];
    pendingPairInvites = [];
    messagesByPartner.clear();
    liveLocations.clear();
    typingByUser.clear();
    adminUsers = [];
    adminPairs = [];
    activeCall = null;
    cameraSession = null;
    myCameraGrants.clear();
    partnerCameraGrants.clear();
    cameraConsentsLoaded = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _fgPositionSub?.cancel();
    _fgLocationTimer?.cancel();
    _wsEventsSub?.cancel();
    _cameraAudioController.close();
    _cameraSwitchController.close();
    firebaseBackend.dispose();
    _api.dispose();
    super.dispose();
  }
}
