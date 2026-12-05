import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';

import '../models/models.dart';
import 'api_service.dart';
import 'firebase_vault_storage.dart';

/// 100% Serverless Firebase Realtime Database Backend (`Firebase Auth` + `Realtime Database` + `Firebase Storage`).
///
/// Privacy & Ultra-Low Latency:
/// - Chat text is encrypted client-side with `PomeCloudCipher` (ChaCha20-Poly1305)
///   before writing to Realtime Database (`textEnc`), so plaintext never touches the cloud.
/// - Media (photos & voice notes) are encrypted as `.pomeb` blobs in Firebase Storage
///   (with automatic encrypted RTDB fallback if Storage is not enabled).
/// - Real-time presence uses native `onDisconnect()` so offline status updates automatically.
class FirebaseBackendService {
  static const String _emailDomain = 'pome.app';

  final PomeCloudCipher _cipher = PomeCloudCipher();
  final _eventsController = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get events => _eventsController.stream;

  final List<StreamSubscription> _subs = [];
  String? _currentUserId;

  FirebaseDatabase get _rtdb => FirebaseDatabase.instance;
  FirebaseAuth get _auth => FirebaseAuth.instance;

  static String usernameToEmail(String username) {
    final clean = username.trim().toLowerCase();
    if (clean.contains('@')) return clean;
    return '$clean@$_emailDomain';
  }

  static String pairKeyOf(String a, String b) {
    final sorted = [a, b]..sort();
    return '${sorted[0]}_${sorted[1]}';
  }

  static DateTime _parseTs(dynamic val) {
    if (val is int) return DateTime.fromMillisecondsSinceEpoch(val);
    if (val is num) return DateTime.fromMillisecondsSinceEpoch(val.toInt());
    if (val is String) return DateTime.tryParse(val) ?? DateTime.now();
    return DateTime.now();
  }

  static Map<String, dynamic> _asMap(dynamic raw) {
    if (raw is Map) {
      return raw.map((k, v) => MapEntry(k.toString(), v));
    }
    return const {};
  }

  UserModel _userFromMap(String uid, Map<String, dynamic> d) {
    LocationPoint? loc;
    if (d['location'] is Map) {
      final lm = _asMap(d['location']);
      lm['userId'] = uid;
      if (lm['updatedAt'] is num) {
        lm['updatedAt'] = _parseTs(lm['updatedAt']).toIso8601String();
      }
      if (lm['lat'] is num && lm['lng'] is num) {
        loc = LocationPoint.fromJson(lm);
      }
    }
    return UserModel(
      id: uid,
      username: (d['username'] ?? '').toString(),
      displayName: (d['displayName'] ?? d['username'] ?? '').toString(),
      role: (d['role'] ?? 'user').toString(),
      avatarColor: (d['avatarColor'] ?? '#FF2D6B').toString(),
      mood: d['mood']?.toString(),
      active: d['active'] != false,
      online: d['online'] == true,
      lastSeenAt: d['lastSeenAt'] != null ? _parseTs(d['lastSeenAt']) : null,
      location: loc,
    );
  }

  Future<String> _encryptText(String plain, String a, String b) async {
    final blob = await _cipher.encryptForPair(
      Uint8List.fromList(utf8.encode(plain)),
      userAId: a,
      userBId: b,
    );
    return base64Encode(blob);
  }

  Future<String> _decryptText(Map<String, dynamic> d, String a, String b) async {
    final enc = d['textEnc']?.toString();
    if (enc != null && enc.isNotEmpty) {
      try {
        final plain = await _cipher.decryptForPair(
          base64Decode(enc),
          userAId: a,
          userBId: b,
        );
        return utf8.decode(plain);
      } catch (_) {}
    }
    return (d['text'] ?? '').toString();
  }

  Future<ChatMessage> _messageFromMap(
    String id,
    Map<String, dynamic> d,
    String partnerA,
    String partnerB,
  ) async {
    final text = await _decryptText(d, partnerA, partnerB);
    return ChatMessage(
      id: id,
      senderId: (d['senderId'] ?? '').toString(),
      receiverId: (d['receiverId'] ?? '').toString(),
      type: (d['type'] ?? 'text').toString(),
      effect: (d['effect'] ?? 'love').toString(),
      text: text,
      lat: (d['lat'] as num?)?.toDouble(),
      lng: (d['lng'] as num?)?.toDouble(),
      mediaId: d['mediaId']?.toString(),
      durationSec: (d['durationSec'] as num?)?.toInt(),
      createdAt: _parseTs(d['createdAt']),
      readAt: d['readAt'] != null ? _parseTs(d['readAt']) : null,
    );
  }

  // ==================== AUTH ====================

  Future<void> _createSuperadminProfile(String uid) async {
    await _rtdb.ref('users/$uid').set({
      'username': 'superadmin',
      'displayName': 'Superadmin',
      'role': 'superadmin',
      'avatarColor': '#FF2D6B',
      'active': true,
      'online': true,
      'lastSeenAt': ServerValue.timestamp,
      'createdAt': ServerValue.timestamp,
    });
  }

  Future<(String, UserModel)> login(String username, String password) async {
    if (!FirebaseVaultStorage.isNativeFirebaseReady) {
      throw ApiException(
        'Firebase sozlanmagan: android/app/google-services.json va ios/Runner/GoogleService-Info.plist qo‘shing.',
      );
    }
    final cleanUser = username.trim().toLowerCase();
    final email = usernameToEmail(cleanUser);

    UserCredential cred;
    try {
      cred = await _auth.signInWithEmailAndPassword(email: email, password: password);
    } on FirebaseAuthException catch (e) {
      if ((e.code == 'user-not-found' || e.code == 'invalid-credential') &&
          cleanUser == 'superadmin') {
        try {
          cred = await _auth.createUserWithEmailAndPassword(email: email, password: password);
        } on FirebaseAuthException catch (ce) {
          if (ce.code == 'email-already-in-use') {
            throw ApiException('Username yoki parol noto‘g‘ri');
          }
          throw ApiException('Firebase kirish xatosi: ${ce.message ?? ce.code}');
        }
        final token = (await cred.user!.getIdToken(true)) ?? cred.user!.uid;
        await _createSuperadminProfile(cred.user!.uid);
        await _markOnlineWithDisconnect(cred.user!.uid);
        _currentUserId = cred.user!.uid;
        final snap = await _rtdb.ref('users/${cred.user!.uid}').get();
        return (token, _userFromMap(cred.user!.uid, _asMap(snap.value)).copyWith(online: true));
      } else {
        switch (e.code) {
          case 'invalid-credential':
          case 'wrong-password':
          case 'user-not-found':
            throw ApiException(
                'Username yoki parol noto‘g‘ri. Superadmin akkauntni to‘g‘ri ochganiga va parol kamida 6 belgi ekaniga ishonch hosil qiling.');
          case 'user-disabled':
            throw ApiException('Akkaunt o‘chirilgan yoki bloklangan.');
          case 'too-many-requests':
            throw ApiException(
                'Juda ko‘p urinish. Bir oz kuting va qayta urinib ko‘ring.');
          case 'network-request-failed':
            throw ApiException('Internet aloqasi yo‘q. Ulanishni tekshiring.');
          default:
            throw ApiException('Firebase kirish xatosi: ${e.message ?? e.code}');
        }
      }
    }

    final uid = cred.user!.uid;
    final token = (await cred.user!.getIdToken(true)) ?? uid;
    DataSnapshot snap;
    try {
      snap = await _rtdb.ref('users/$uid').get();
    } catch (_) {
      // Retry once after refreshing RTDB auth connection (handles account switch race)
      await Future<void>.delayed(const Duration(milliseconds: 350));
      snap = await _rtdb.ref('users/$uid').get();
    }
    if (!snap.exists || snap.value is! Map) {
      if (cleanUser == 'superadmin') {
        await _createSuperadminProfile(uid);
      } else {
        // Self-heal missing RTDB profile for a valid Firebase Auth user
        await _rtdb.ref('users/$uid').set({
          'username': cleanUser,
          'displayName': cleanUser,
          'role': 'user',
          'avatarColor': '#FF2D6B',
          'active': true,
          'online': true,
          'lastSeenAt': ServerValue.timestamp,
          'createdAt': ServerValue.timestamp,
        });
      }
      snap = await _rtdb.ref('users/$uid').get();
    }
    if (!snap.exists || snap.value is! Map) {
      throw ApiException('Foydalanuvchi profili Realtime Database da topilmadi');
    }
    final user = _userFromMap(uid, _asMap(snap.value));
    if (!user.active) {
      await _auth.signOut();
      throw ApiException('Akkaunt Superadmin tomonidan bloklangan');
    }

    await _markOnlineWithDisconnect(uid);
    _currentUserId = uid;
    return (token, user.copyWith(online: true));
  }

  Future<void> _markOnlineWithDisconnect(String uid) async {
    final ref = _rtdb.ref('users/$uid');
    await ref.update({
      'online': true,
      'lastSeenAt': ServerValue.timestamp,
    });
    try {
      await ref.onDisconnect().update({
        'online': false,
        'lastSeenAt': ServerValue.timestamp,
      });
    } catch (_) {}
  }

  Future<UserModel?> tryRestoreSession() async {
    if (!FirebaseVaultStorage.isNativeFirebaseReady) return null;
    final fbUser = _auth.currentUser;
    if (fbUser == null) return null;
    final snap = await _rtdb.ref('users/${fbUser.uid}').get();
    if (!snap.exists || snap.value is! Map) return null;
    final user = _userFromMap(fbUser.uid, _asMap(snap.value));
    if (!user.active) {
      await _auth.signOut();
      return null;
    }
    _currentUserId = fbUser.uid;
    await _markOnlineWithDisconnect(fbUser.uid);
    return user.copyWith(online: true);
  }

  Future<void> logout() async {
    final uid = _currentUserId ?? _auth.currentUser?.uid;
    stopRealtimeListeners();
    if (uid != null && FirebaseVaultStorage.isNativeFirebaseReady) {
      try {
        await _rtdb.ref('users/$uid').update({
          'online': false,
          'lastSeenAt': ServerValue.timestamp,
        });
      } catch (_) {}
    }
    _currentUserId = null;
    try {
      await _auth.signOut();
    } catch (_) {}
  }

  Future<void> changePassword(String currentPassword, String newPassword) async {
    final user = _auth.currentUser;
    if (user == null || user.email == null) {
      throw ApiException('Avtorizatsiya talab qilinadi');
    }
    final cred = EmailAuthProvider.credential(email: user.email!, password: currentPassword);
    await user.reauthenticateWithCredential(cred);
    await user.updatePassword(newPassword);
  }

  void _emit(Map<String, dynamic> event) {
    if (!_eventsController.isClosed) {
      _eventsController.add(event);
    }
  }

  String _requireUid() {
    final uid = _auth.currentUser?.uid;
    if (uid == null) {
      throw ApiException('Avtorizatsiya talab qilinadi');
    }
    return uid;
  }

  Future<UserModel> updateMood(String? mood) async {
    final uid = _requireUid();
    await _rtdb.ref('users/$uid/mood').set(mood);
    final snap = await _rtdb.ref('users/$uid').get();
    return _userFromMap(uid, _asMap(snap.value));
  }

  /// Ends or declines a WebRTC/Firebase call in Realtime Database and clears both users' inboxes.
  Future<void> endOrDeclineCall({
    required String callId,
    required String partnerId,
    String status = 'ended',
  }) async {
    final myId = _auth.currentUser?.uid;
    if (myId == null || callId.isEmpty) return;
    try {
      await _rtdb.ref('calls/$callId').update({
        'status': status,
        'endedAt': ServerValue.timestamp,
      });
    } catch (_) {}
    try {
      await _rtdb.ref('userCalls/$myId/$callId').remove();
    } catch (_) {}
    try {
      await _rtdb.ref('userCalls/$partnerId/$callId').remove();
    } catch (_) {}
  }

  // ==================== REALTIME LISTENERS ====================

  Future<void> startRealtimeListeners(String myUserId) async {
    stopRealtimeListeners();
    _currentUserId = myUserId;
    final listenStartMs = DateTime.now().millisecondsSinceEpoch;

    // 1. Incoming WebRTC calls (added, updated, or cancelled by caller)
    final userCallsRef = _rtdb.ref('userCalls/$myUserId');
    _subs.add(
      userCallsRef.onChildAdded.listen((ev) {
        final d = _asMap(ev.snapshot.value);
        if (d.isEmpty || d['status'] != 'ringing') return;
        _emit({
          'event': 'call_invite',
          'callId': (d['callId'] ?? ev.snapshot.key ?? '').toString(),
          'fromUserId': (d['callerId'] ?? '').toString(),
          'fromName': (d['callerName'] ?? 'Sherigingiz').toString(),
          'video': d['video'] == true,
        });
      }, onError: (_) {}),
    );
    _subs.add(
      userCallsRef.onChildChanged.listen((ev) {
        final d = _asMap(ev.snapshot.value);
        final st = (d['status'] ?? '').toString();
        final cid = (d['callId'] ?? ev.snapshot.key ?? '').toString();
        if (st == 'ended' || st == 'declined') {
          _emit({'event': st == 'declined' ? 'call_decline' : 'call_end', 'callId': cid});
        }
      }, onError: (_) {}),
    );
    _subs.add(
      userCallsRef.onChildRemoved.listen((ev) {
        final cid = ev.snapshot.key ?? '';
        if (cid.isNotEmpty) {
          _emit({'event': 'call_end', 'callId': cid});
        }
      }, onError: (_) {}),
    );

    // 1b. Incoming & active foreground-only camera sessions over Realtime DB
    _subs.add(
      _rtdb.ref('userCameraSessions/$myUserId').onChildAdded.listen((ev) {
        final sid = ev.snapshot.key ?? '';
        if (sid.isEmpty) return;
        _watchCameraSession(sid, myUserId, listenStartMs: listenStartMs);
      }, onError: (_) {}),
    );

    // 2. Subscribe to existing & newly created pairs' presence, live GPS, typing & E2E messages
    final userPairsRef = _rtdb.ref('userPairs/$myUserId');
    _subs.add(
      userPairsRef.onChildAdded.listen((ev) {
        final partnerId = ev.snapshot.key ?? '';
        if (partnerId.isEmpty || _watchedPartners.contains(partnerId)) return;
        _watchedPartners.add(partnerId);
        final partnerSubs = <StreamSubscription<dynamic>>[];
        _partnerSubs[partnerId] = partnerSubs;
        final pk = pairKeyOf(myUserId, partnerId);

        // Partner user node (presence + live location + mood)
        partnerSubs.add(
          _rtdb.ref('users/$partnerId').onValue.listen((ev) {
            if (!ev.snapshot.exists) return;
            final u = _userFromMap(partnerId, _asMap(ev.snapshot.value));
            _emit({
              'event': 'presence',
              'userId': u.id,
              'online': u.online,
              'lastSeenAt': u.lastSeenAt?.toIso8601String(),
            });
            _emit({'event': 'mood_update', 'userId': u.id, 'mood': u.mood});
            if (u.location != null) {
              final l = u.location!;
              _emit({
                'event': 'location_update',
                'location': {
                  'userId': l.userId,
                  'lat': l.lat,
                  'lng': l.lng,
                  'accuracy': l.accuracy,
                  'speed': l.speed,
                  'heading': l.heading,
                  'battery': l.battery,
                  'isBackground': l.isBackground,
                  'devicePoweredOff': l.devicePoweredOff,
                  'updatedAt': l.updatedAt.toIso8601String(),
                },
              });
            }
          }, onError: (_) {}),
        );

        // Pair messages stream (new messages since listener start + real-time read receipts)
        partnerSubs.add(
          _rtdb
              .ref('messages/$pk')
              .orderByChild('createdAt')
              .startAt(listenStartMs - 5000)
              .onChildAdded
              .listen((ev) async {
            final id = ev.snapshot.key ?? '';
            if (id.isEmpty) return;
            final msg = await _messageFromMap(id, _asMap(ev.snapshot.value), myUserId, partnerId);
            _emit({'event': 'message', 'message': msg.toJson()});
          }, onError: (_) {}),
        );
        partnerSubs.add(
          _rtdb.ref('messages/$pk').limitToLast(40).onChildChanged.listen((ev) {
            final id = ev.snapshot.key ?? '';
            if (id.isEmpty) return;
            final d = _asMap(ev.snapshot.value);
            if (d['readAt'] != null && d['senderId'] == myUserId) {
              _emit({
                'event': 'messages_read',
                'byUserId': partnerId,
                'messageIds': [id],
              });
            }
          }, onError: (_) {}),
        );

        // Typing indicator
        partnerSubs.add(
          _rtdb.ref('typing/$pk/$partnerId').onValue.listen((ev) {
            _emit({
              'event': 'typing',
              'userId': partnerId,
              'isTyping': ev.snapshot.value == true,
            });
          }, onError: (_) {}),
        );

        // Real-time Firebase camera consent sync (both directions)
        void emitConsent(String ownerId, String granteeId, DataSnapshot snap) {
          final consent = snap.exists ? _consentFromMap(partnerId, _asMap(snap.value)) : null;
          _emit({
            'event': 'camera_consent_updated',
            'ownerId': ownerId,
            'granteeId': granteeId,
            'consent': consent == null
                ? null
                : {
                    'active': consent.active,
                    'status': consent.status,
                    'grantedAt': consent.grantedAt?.toIso8601String(),
                    'allowedUntil': consent.allowedUntil?.toIso8601String(),
                    'windowDays': consent.windowDays,
                  },
          });
        }

        partnerSubs.add(
          _rtdb.ref('cameraConsents/${myUserId}_$partnerId').onValue.listen(
                (ev) => emitConsent(myUserId, partnerId, ev.snapshot),
                onError: (_) {},
              ),
        );
        partnerSubs.add(
          _rtdb.ref('cameraConsents/${partnerId}_$myUserId').onValue.listen(
                (ev) => emitConsent(partnerId, myUserId, ev.snapshot),
                onError: (_) {},
              ),
        );
      }, onError: (_) {}),
    );
    _subs.add(
      userPairsRef.onChildRemoved.listen((ev) {
        final partnerId = ev.snapshot.key ?? '';
        if (partnerId.isEmpty) return;
        _watchedPartners.remove(partnerId);
        final subs = _partnerSubs.remove(partnerId);
        if (subs != null) {
          for (final s in subs) {
            s.cancel();
          }
        }
      }, onError: (_) {}),
    );
  }

  final Set<String> _watchedPartners = {};
  final Map<String, List<StreamSubscription<dynamic>>> _partnerSubs = {};
  final Map<String, StreamSubscription<dynamic>> _cameraSessionSubs = {};

  void _unwatchCameraSession(String sid, String myUserId, {bool removeInbox = false}) {
    final sub = _cameraSessionSubs.remove(sid);
    sub?.cancel();
    if (removeInbox) {
      unawaited(_rtdb.ref('userCameraSessions/$myUserId/$sid').remove().catchError((_) {}));
    }
  }

  void _watchCameraSession(String sid, String myUserId, {int? listenStartMs}) {
    if (_cameraSessionSubs.containsKey(sid)) return;
    String lastStatus = '';
    int lastFrameSeq = -1;
    int lastAudioSeq = -1;
    int lastLensSeq = -1;
    final sub = _rtdb.ref('cameraSessions/$sid').onValue.listen((ev) {
      if (!ev.snapshot.exists) {
        _unwatchCameraSession(sid, myUserId, removeInbox: true);
        return;
      }
      final d = _asMap(ev.snapshot.value);
      final status = (d['status'] ?? '').toString();
      final targetId = (d['targetId'] ?? '').toString();
      final requesterId = (d['requesterId'] ?? '').toString();
      final requesterName = (d['requesterName'] ?? 'Sherigingiz').toString();

      // Ignore and clean up stale/already-finished sessions from prior logins
      final createdAtMs = (d['createdAt'] as num?)?.toInt();
      final isStale = listenStartMs != null &&
          createdAtMs != null &&
          (listenStartMs - createdAtMs) > 3 * 60 * 1000;
      if (lastStatus.isEmpty && (status == 'stopped' || status == 'declined' || isStale)) {
        _unwatchCameraSession(sid, myUserId, removeInbox: true);
        return;
      }

      if (status != lastStatus) {
        lastStatus = status;
        if (status == 'pending' && targetId == myUserId) {
          _emit({
            'event': 'camera_request',
            'sessionId': sid,
            'fromUserId': requesterId,
            'fromName': requesterName,
          });
        } else if (status == 'approved' && d['autoApproved'] == true && targetId == myUserId) {
          _emit({
            'event': 'camera_auto_connect',
            'sessionId': sid,
            'targetId': targetId,
            'fromUserId': requesterId,
            'fromName': requesterName,
          });
        } else if (status == 'approved') {
          _emit({'event': 'camera_accept', 'sessionId': sid});
        } else if (status == 'declined') {
          _emit({'event': 'camera_decline', 'sessionId': sid});
          _unwatchCameraSession(sid, myUserId, removeInbox: true);
          return;
        } else if (status == 'stopped') {
          _emit({
            'event': 'camera_stop',
            'sessionId': sid,
            'reason': (d['stopReason'] ?? 'user_stopped').toString(),
          });
          _unwatchCameraSession(sid, myUserId, removeInbox: true);
          return;
        }
      }

      // Only the requester (viewer) needs incoming video/audio frames — avoids self-echo on target
      if (requesterId == myUserId) {
        final fSeq = (d['frameSeq'] as num?)?.toInt() ?? -1;
        if (fSeq > lastFrameSeq && d['frameBase64'] != null) {
          lastFrameSeq = fSeq;
          _emit({
            'event': 'camera_frame',
            'sessionId': sid,
            'frameBase64': d['frameBase64'].toString(),
          });
        }
        final aSeq = (d['audioSeq'] as num?)?.toInt() ?? -1;
        if (aSeq > lastAudioSeq && d['audioBase64'] != null) {
          lastAudioSeq = aSeq;
          _emit({
            'event': 'camera_audio',
            'sessionId': sid,
            'audioBase64': d['audioBase64'].toString(),
          });
        }
      }
      final lSeq = (d['lensSeq'] as num?)?.toInt() ?? -1;
      if (lSeq > lastLensSeq && d['requestedLens'] != null && targetId == myUserId) {
        lastLensSeq = lSeq;
        _emit({
          'event': 'camera_switch',
          'sessionId': sid,
          'lens': d['requestedLens'].toString(),
        });
      }
    }, onError: (_) {});
    _cameraSessionSubs[sid] = sub;
  }

  Future<void> requestCameraSession({
    required String sessionId,
    required String myUserId,
    required String myDisplayName,
    required String partnerId,
    bool autoApproved = false,
  }) async {
    _watchCameraSession(sessionId, myUserId);
    await _rtdb.ref('cameraSessions/$sessionId').set({
      'sessionId': sessionId,
      'requesterId': myUserId,
      'requesterName': myDisplayName,
      'targetId': partnerId,
      'status': autoApproved ? 'approved' : 'pending',
      'autoApproved': autoApproved,
      'createdAt': ServerValue.timestamp,
    });
    await _rtdb.ref('userCameraSessions/$partnerId/$sessionId').set(true);
    await _rtdb.ref('userCameraSessions/$myUserId/$sessionId').set(true);
  }

  Future<void> updateCameraSession(String sessionId, Map<String, dynamic> patch) async {
    try {
      await _rtdb.ref('cameraSessions/$sessionId').update(patch);
      final st = patch['status']?.toString();
      if ((st == 'stopped' || st == 'declined') && _currentUserId != null) {
        _unwatchCameraSession(sessionId, _currentUserId!, removeInbox: true);
      }
    } catch (_) {}
  }

  void stopRealtimeListeners() {
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    for (final list in _partnerSubs.values) {
      for (final s in list) {
        s.cancel();
      }
    }
    _partnerSubs.clear();
    _watchedPartners.clear();
    for (final s in _cameraSessionSubs.values) {
      s.cancel();
    }
    _cameraSessionSubs.clear();
  }

  // ==================== CHATS & E2E MESSAGES ====================

  Future<List<ChatSummary>> fetchChats() async {
    final myId = _auth.currentUser?.uid;
    if (myId == null) return [];
    final upSnap = await _rtdb.ref('userPairs/$myId').get();
    final pairMap = _asMap(upSnap.value);
    final out = <ChatSummary>[];
    for (final partnerId in pairMap.keys) {
      final pSnap = await _rtdb.ref('users/$partnerId').get();
      if (!pSnap.exists) continue;
      final partner = _userFromMap(partnerId, _asMap(pSnap.value));
      final pk = pairKeyOf(myId, partnerId);
      final lastSnap = await _rtdb.ref('messages/$pk').limitToLast(40).get();
      ChatMessage? lastMsg;
      int unreadCount = 0;
      if (lastSnap.exists && lastSnap.value is Map) {
        final entries = _asMap(lastSnap.value).entries.toList();
        final decoded = <ChatMessage>[];
        for (final e in entries) {
          final raw = _asMap(e.value);
          if (raw['senderId'] == partnerId && raw['readAt'] == null) {
            unreadCount++;
          }
          decoded.add(await _messageFromMap(e.key, raw, myId, partnerId));
        }
        decoded.sort((a, b) => a.createdAt.compareTo(b.createdAt));
        if (decoded.isNotEmpty) {
          lastMsg = decoded.last;
        }
      }
      out.add(ChatSummary(partner: partner, lastMessage: lastMsg, unreadCount: unreadCount));
    }
    return out;
  }

  Future<(UserModel?, List<ChatMessage>)> fetchMessages(String partnerId) async {
    final myId = _requireUid();
    final pSnap = await _rtdb.ref('users/$partnerId').get();
    final partner = pSnap.exists ? _userFromMap(partnerId, _asMap(pSnap.value)) : null;
    final pk = pairKeyOf(myId, partnerId);
    final snap = await _rtdb.ref('messages/$pk').limitToLast(200).get();
    final msgs = <ChatMessage>[];
    if (snap.exists && snap.value is Map) {
      final entries = _asMap(snap.value).entries.toList();
      for (final e in entries) {
        msgs.add(await _messageFromMap(e.key, _asMap(e.value), myId, partnerId));
      }
      msgs.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    }
    return (partner, msgs);
  }

  Future<ChatMessage> sendMessage(
    String partnerId, {
    required String text,
    String type = 'text',
    String effect = 'love',
    double? lat,
    double? lng,
    String? mediaId,
    String? firebasePath,
    int? durationSec,
  }) async {
    final myId = _requireUid();
    final pk = pairKeyOf(myId, partnerId);
    final textEnc = await _encryptText(text, myId, partnerId);
    final now = DateTime.now();
    final ref = _rtdb.ref('messages/$pk').push();
    await ref.set({
      'senderId': myId,
      'receiverId': partnerId,
      'type': type,
      'effect': effect,
      'textEnc': textEnc,
      if (lat != null) 'lat': lat,
      if (lng != null) 'lng': lng,
      if (mediaId != null) 'mediaId': mediaId,
      if (firebasePath != null) 'firebasePath': firebasePath,
      if (durationSec != null) 'durationSec': durationSec,
      'createdAt': now.millisecondsSinceEpoch,
    });
    return ChatMessage(
      id: ref.key ?? 'm_${now.millisecondsSinceEpoch}',
      senderId: myId,
      receiverId: partnerId,
      type: type,
      effect: effect,
      text: text,
      lat: lat,
      lng: lng,
      mediaId: mediaId,
      durationSec: durationSec,
      createdAt: now,
    );
  }

  Future<void> markRead(String partnerId) async {
    final myId = _auth.currentUser?.uid;
    if (myId == null) return;
    final pk = pairKeyOf(myId, partnerId);
    final snap = await _rtdb.ref('messages/$pk').limitToLast(40).get();
    if (!snap.exists || snap.value is! Map) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final updates = <String, dynamic>{};
    for (final e in _asMap(snap.value).entries) {
      final d = _asMap(e.value);
      if (d['senderId'] == partnerId && d['readAt'] == null) {
        updates['${e.key}/readAt'] = nowMs;
      }
    }
    if (updates.isNotEmpty) {
      await _rtdb.ref('messages/$pk').update(updates);
    }
  }

  Future<void> sendTyping(String partnerId, bool isTyping) async {
    final myId = _auth.currentUser?.uid;
    if (myId == null) return;
    final pk = pairKeyOf(myId, partnerId);
    await _rtdb.ref('typing/$pk/$myId').set(isTyping);
  }

  Future<String?> fetchMediaFirebasePath(String partnerId, String mediaId) async {
    final myId = _auth.currentUser?.uid;
    if (myId == null) return null;
    final pk = pairKeyOf(myId, partnerId);
    return 'pome_media/$pk/$mediaId.pomeb';
  }

  // ==================== LOCATION ====================

  Future<LocationPoint> sendLocation({
    required double lat,
    required double lng,
    double? accuracy,
    double? speed,
    double? heading,
    int? battery,
    bool isBackground = false,
  }) async {
    final myId = _requireUid();
    final now = DateTime.now();
    await _rtdb.ref('users/$myId/location').set({
      'lat': lat,
      'lng': lng,
      if (accuracy != null) 'accuracy': accuracy,
      if (speed != null) 'speed': speed,
      if (heading != null) 'heading': heading,
      if (battery != null) 'battery': battery,
      'isBackground': isBackground,
      'devicePoweredOff': false,
      'updatedAt': now.millisecondsSinceEpoch,
    });
    return LocationPoint(
      userId: myId,
      lat: lat,
      lng: lng,
      accuracy: accuracy,
      speed: speed,
      heading: heading,
      battery: battery,
      isBackground: isBackground,
      updatedAt: now,
    );
  }

  Future<LocationPoint?> fetchPartnerLocation(String partnerId) async {
    final snap = await _rtdb.ref('users/$partnerId').get();
    if (!snap.exists) return null;
    return _userFromMap(partnerId, _asMap(snap.value)).location;
  }

  // ==================== SUPERADMIN ====================

  Future<(List<UserModel>, List<PairModel>)> fetchAdminOverview() async {
    final usersSnap = await _rtdb.ref('users').get();
    final users = <UserModel>[];
    if (usersSnap.exists && usersSnap.value is Map) {
      for (final e in _asMap(usersSnap.value).entries) {
        users.add(_userFromMap(e.key, _asMap(e.value)));
      }
    }
    final byId = {for (final u in users) u.id: u};

    final pairsSnap = await _rtdb.ref('pairs').get();
    final pairs = <PairModel>[];
    if (pairsSnap.exists && pairsSnap.value is Map) {
      for (final e in _asMap(pairsSnap.value).entries) {
        final d = _asMap(e.value);
        final a = (d['userAId'] ?? '').toString();
        final b = (d['userBId'] ?? '').toString();
        pairs.add(
          PairModel(
            id: e.key,
            userAId: a,
            userBId: b,
            label: (d['label'] ?? '').toString(),
            userA: byId[a],
            userB: byId[b],
            createdAt: _parseTs(d['createdAt']),
          ),
        );
      }
    }
    return (users, pairs);
  }

  Future<UserModel> createUser({
    required String username,
    required String displayName,
    required String password,
    String? avatarColor,
    String? partnerId,
    String? pairLabel,
  }) async {
    final clean = username.trim().toLowerCase();
    final email = usernameToEmail(clean);
    final tempName = 'pome_admin_create_${DateTime.now().millisecondsSinceEpoch}';
    final secondaryApp = await Firebase.initializeApp(
      name: tempName,
      options: Firebase.app().options,
    );
    try {
      final secAuth = FirebaseAuth.instanceFor(app: secondaryApp);
      final cred = await secAuth.createUserWithEmailAndPassword(
        email: email,
        password: password,
      );
      final uid = cred.user!.uid;
      await secAuth.signOut();

      await _rtdb.ref('users/$uid').set({
        'username': clean,
        'displayName': displayName.trim(),
        'role': 'user',
        'avatarColor': avatarColor ?? '#FF2D6B',
        'active': true,
        'online': false,
        'createdAt': ServerValue.timestamp,
      });

      if (partnerId != null && partnerId.isNotEmpty) {
        await createPair(uid, partnerId, label: pairLabel ?? '');
      }
      final snap = await _rtdb.ref('users/$uid').get();
      return _userFromMap(uid, _asMap(snap.value));
    } finally {
      await secondaryApp.delete();
    }
  }

  Future<UserModel> updateUser(
    String userId, {
    String? displayName,
    bool? active,
  }) async {
    final updates = <String, dynamic>{};
    if (displayName != null) updates['displayName'] = displayName;
    if (active != null) updates['active'] = active;
    if (updates.isNotEmpty) {
      await _rtdb.ref('users/$userId').update(updates);
    }
    final snap = await _rtdb.ref('users/$userId').get();
    return _userFromMap(userId, _asMap(snap.value));
  }

  Future<void> deleteUser(String userId) async {
    final upSnap = await _rtdb.ref('userPairs/$userId').get();
    if (upSnap.exists && upSnap.value is Map) {
      for (final partnerId in _asMap(upSnap.value).keys) {
        final pk = pairKeyOf(userId, partnerId);
        await _rtdb.ref('userPairs/$partnerId/$userId').remove();
        await _rtdb.ref('pairs/$pk').remove();
        await _rtdb.ref('cameraConsents/${userId}_$partnerId').remove();
        await _rtdb.ref('cameraConsents/${partnerId}_$userId').remove();
      }
      await _rtdb.ref('userPairs/$userId').remove();
    }
    await _rtdb.ref('users/$userId').remove();
  }

  Future<PairModel> createPair(String userAId, String userBId, {String label = ''}) async {
    final pk = pairKeyOf(userAId, userBId);
    final now = DateTime.now();
    await _rtdb.ref('pairs/$pk').set({
      'userAId': userAId,
      'userBId': userBId,
      'label': label,
      'createdAt': now.millisecondsSinceEpoch,
    });
    await _rtdb.ref('userPairs/$userAId/$userBId').set(pk);
    await _rtdb.ref('userPairs/$userBId/$userAId').set(pk);
    return PairModel(
      id: pk,
      userAId: userAId,
      userBId: userBId,
      label: label,
      createdAt: now,
    );
  }

  Future<void> deletePair(String pairId) async {
    final snap = await _rtdb.ref('pairs/$pairId').get();
    if (snap.exists && snap.value is Map) {
      final d = _asMap(snap.value);
      final a = (d['userAId'] ?? '').toString();
      final b = (d['userBId'] ?? '').toString();
      if (a.isNotEmpty && b.isNotEmpty) {
        await _rtdb.ref('userPairs/$a/$b').remove();
        await _rtdb.ref('userPairs/$b/$a').remove();
        await _rtdb.ref('cameraConsents/${a}_$b').remove();
        await _rtdb.ref('cameraConsents/${b}_$a').remove();
      }
    }
    await _rtdb.ref('pairs/$pairId').remove();
  }

  // ==================== CAMERA CONSENTS ====================

  Future<List<(String, CameraConsentState?, CameraConsentState?)>> fetchCameraConsents() async {
    final myId = _auth.currentUser?.uid;
    if (myId == null) return [];
    final upSnap = await _rtdb.ref('userPairs/$myId').get();
    final out = <(String, CameraConsentState?, CameraConsentState?)>[];
    for (final partnerId in _asMap(upSnap.value).keys) {
      final mineSnap = await _rtdb.ref('cameraConsents/${myId}_$partnerId').get();
      final partnerSnap = await _rtdb.ref('cameraConsents/${partnerId}_$myId').get();
      out.add((
        partnerId,
        mineSnap.exists ? _consentFromMap(partnerId, _asMap(mineSnap.value)) : null,
        partnerSnap.exists ? _consentFromMap(partnerId, _asMap(partnerSnap.value)) : null,
      ));
    }
    return out;
  }

  CameraConsentState _consentFromMap(String partnerId, Map<String, dynamic> d) {
    final exp = _parseTs(d['expiresAt']);
    final active = d['revokedAt'] == null &&
        d['status'] != 'revoked' &&
        exp.isAfter(DateTime.now());
    return CameraConsentState(
      partnerId: partnerId,
      active: active,
      status: active ? 'allowed' : 'expired',
      grantedAt: _parseTs(d['grantedAt']),
      allowedUntil: exp,
      windowDays: (d['windowDays'] as num?)?.toInt() ?? 365,
    );
  }

  Future<CameraConsentState> grantCameraConsent(String partnerId, {int days = 365}) async {
    final myId = _requireUid();
    final now = DateTime.now();
    final exp = now.add(Duration(days: days));
    await _rtdb.ref('cameraConsents/${myId}_$partnerId').set({
      'ownerId': myId,
      'granteeId': partnerId,
      'status': 'allowed',
      'grantedAt': now.millisecondsSinceEpoch,
      'expiresAt': exp.millisecondsSinceEpoch,
      'windowDays': days,
      'revokedAt': null,
    });
    return CameraConsentState(
      partnerId: partnerId,
      active: true,
      status: 'allowed',
      grantedAt: now,
      allowedUntil: exp,
      windowDays: days,
    );
  }

  Future<void> revokeCameraConsent(String partnerId) async {
    final myId = _requireUid();
    await _rtdb.ref('cameraConsents/${myId}_$partnerId').update({
      'status': 'revoked',
      'revokedAt': ServerValue.timestamp,
    });
  }

  void dispose() {
    stopRealtimeListeners();
    _eventsController.close();
  }
}
