import 'dart:async';
import 'dart:convert';

import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'firebase_vault_storage.dart';

/// Ultra-low-latency, End-to-End Encrypted WebRTC Call Engine over Firebase Realtime Database.
///
/// Security & Latency guarantees:
/// 1. Media (Audio/Video) travels peer-to-peer over UDP using mandatory DTLS-SRTP
///    encryption (zero server relay delay, ~30-80ms latency).
/// 2. Signaling (SDP Offer/Answer + Trickle ICE candidates) is encrypted client-side
///    with `PomeCloudCipher` (ChaCha20-Poly1305 AEAD, pair-derived 256-bit key)
///    before being written to Firebase Realtime Database (`calls/{callId}`).
/// 3. Camera/Mic ONLY initialize when the user explicitly starts or accepts a call,
///    and immediately release hardware on hangup or dispose.
class WebRtcCallService extends ChangeNotifier {
  static const Map<String, dynamic> _iceConfiguration = {
    'iceServers': [
      {'urls': 'stun:stun.l.google.com:19302'},
      {'urls': 'stun:stun1.l.google.com:19302'},
      {'urls': 'stun:stun2.l.google.com:19302'},
      {'urls': 'stun:stun.cloudflare.com:3478'},
    ],
    'sdpSemantics': 'unified-plan',
    'iceCandidatePoolSize': 4,
  };

  final PomeCloudCipher _cipher = PomeCloudCipher();
  final RTCVideoRenderer localRenderer = RTCVideoRenderer();
  final RTCVideoRenderer remoteRenderer = RTCVideoRenderer();

  RTCPeerConnection? _pc;
  MediaStream? _localStream;
  MediaStream? _remoteStream;
  StreamSubscription<DatabaseEvent>? _callSub;
  StreamSubscription<DatabaseEvent>? _remoteIceSub;

  bool _renderersReady = false;
  bool _disposed = false;
  bool _remoteDescriptionSet = false;
  final List<RTCIceCandidate> _pendingRemoteCandidates = [];

  bool isConnected = false;
  bool hasRemoteVideo = false;
  bool hasLocalVideo = false;
  bool isFrontCamera = true;
  String? error;
  String connectionStateLabel = 'DTLS-SRTP E2E ulanmoqda...';

  String? _activeCallId;
  String? _myUserId;
  String? _partnerId;
  VoidCallback? onRemoteEnded;

  FirebaseDatabase get _rtdb => FirebaseDatabase.instance;

  Future<void> _ensureRenderers() async {
    if (_renderersReady) return;
    await localRenderer.initialize();
    await remoteRenderer.initialize();
    _renderersReady = true;
  }

  Future<String> _encryptJson(Map<String, dynamic> payload) async {
    final raw = Uint8List.fromList(utf8.encode(jsonEncode(payload)));
    final blob = await _cipher.encryptForPair(
      raw,
      userAId: _myUserId ?? '',
      userBId: _partnerId ?? '',
    );
    return base64Encode(blob);
  }

  Future<Map<String, dynamic>?> _decryptJson(String? b64) async {
    if (b64 == null || b64.isEmpty) return null;
    try {
      final blob = base64Decode(b64);
      final plain = await _cipher.decryptForPair(
        blob,
        userAId: _myUserId ?? '',
        userBId: _partnerId ?? '',
      );
      return jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  Future<void> _openLocalMedia({required bool video}) async {
    final constraints = <String, dynamic>{
      'audio': {
        'echoCancellation': true,
        'noiseSuppression': true,
        'autoGainControl': true,
      },
      'video': video
          ? {
              'facingMode': 'user',
              'width': {'ideal': 640, 'max': 1280},
              'height': {'ideal': 480, 'max': 720},
              'frameRate': {'ideal': 30, 'max': 30},
            }
          : false,
    };
    _localStream = await navigator.mediaDevices.getUserMedia(constraints);
    localRenderer.srcObject = _localStream;
    hasLocalVideo = video && (_localStream?.getVideoTracks().isNotEmpty ?? false);
    if (!_disposed) notifyListeners();
  }

  Future<RTCPeerConnection> _createPeerConnection({
    required DatabaseReference callRef,
    required String localIceNode,
  }) async {
    final pc = await createPeerConnection(_iceConfiguration);

    if (_localStream != null) {
      for (final track in _localStream!.getTracks()) {
        await pc.addTrack(track, _localStream!);
      }
    }

    pc.onIceCandidate = (candidate) async {
      if (candidate.candidate == null || _disposed) return;
      try {
        final enc = await _encryptJson({
          'candidate': candidate.candidate,
          'sdpMid': candidate.sdpMid,
          'sdpMLineIndex': candidate.sdpMLineIndex,
        });
        await callRef.child(localIceNode).push().set({
          'enc': enc,
          'ts': ServerValue.timestamp,
        });
      } catch (_) {}
    };

    pc.onTrack = (event) async {
      if (_disposed) return;
      if (event.streams.isNotEmpty) {
        _remoteStream = event.streams.first;
        remoteRenderer.srcObject = _remoteStream;
      } else if (event.track.kind == 'video' || event.track.kind == 'audio') {
        _remoteStream ??= await createLocalMediaStream('remote');
        if (_disposed) return;
        await _remoteStream!.addTrack(event.track);
        remoteRenderer.srcObject = _remoteStream;
      }
      if (event.track.kind == 'video') {
        hasRemoteVideo = true;
      }
      if (!_disposed) notifyListeners();
    };

    pc.onConnectionState = (state) {
      if (_disposed) return;
      switch (state) {
        case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
          isConnected = true;
          connectionStateLabel = 'E2E Shifrlangan (DTLS-SRTP • P2P)';
          break;
        case RTCPeerConnectionState.RTCPeerConnectionStateConnecting:
          connectionStateLabel = 'P2P ulanmoqda...';
          break;
        case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
        case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
          isConnected = false;
          connectionStateLabel = 'Aloqa qayta tiklanmoqda...';
          break;
        case RTCPeerConnectionState.RTCPeerConnectionStateClosed:
          isConnected = false;
          connectionStateLabel = 'Yakunlandi';
          break;
        default:
          break;
      }
      notifyListeners();
    };

    return pc;
  }

  /// Caller starts a low-latency encrypted P2P WebRTC call via Realtime Database signaling.
  Future<void> startOutgoingCall({
    required String callId,
    required String myUserId,
    required String myDisplayName,
    required String partnerId,
    required bool video,
  }) async {
    await hangUp(updateDatabase: false);
    _activeCallId = callId;
    _myUserId = myUserId;
    _partnerId = partnerId;
    error = null;
    _remoteDescriptionSet = false;
    var settingRemoteDescription = false;
    _pendingRemoteCandidates.clear();

    try {
      await _ensureRenderers();
      await _openLocalMedia(video: video);

      final callRef = _rtdb.ref('calls/$callId');
      _pc = await _createPeerConnection(
        callRef: callRef,
        localIceNode: 'offerCandidates',
      );

      final offer = await _pc!.createOffer({
        'offerToReceiveAudio': true,
        'offerToReceiveVideo': video,
      });
      final encryptedOffer = await _encryptJson({
        'type': offer.type,
        'sdp': offer.sdp,
      });

      // Write call node BEFORE setLocalDescription so early offerCandidates aren't wiped by set().
      await callRef.set({
        'callId': callId,
        'callerId': myUserId,
        'callerName': myDisplayName,
        'calleeId': partnerId,
        'video': video,
        'status': 'ringing',
        'offerEnc': encryptedOffer,
        'e2e': 'POMEB1+DTLS-SRTP',
        'createdAt': ServerValue.timestamp,
      });

      await _pc!.setLocalDescription(offer);

      // Notify callee's incoming call inbox
      await _rtdb.ref('userCalls/$partnerId/$callId').set({
        'callId': callId,
        'callerId': myUserId,
        'callerName': myDisplayName,
        'video': video,
        'status': 'ringing',
        'createdAt': ServerValue.timestamp,
      });

      // Watch for encrypted SDP answer or remote hangup/decline
      _callSub = callRef.onValue.listen((event) async {
        if (_disposed) return;
        try {
          final raw = event.snapshot.value;
          if (raw is! Map) return;
          final data = Map<String, dynamic>.from(raw);
          final status = (data['status'] ?? '').toString();
          if (status == 'declined' || status == 'ended') {
            onRemoteEnded?.call();
            return;
          }
          final answerEnc = data['answerEnc']?.toString();
          if (!_remoteDescriptionSet &&
              !settingRemoteDescription &&
              answerEnc != null &&
              answerEnc.isNotEmpty) {
            settingRemoteDescription = true;
            try {
              final dec = await _decryptJson(answerEnc);
              if (dec != null && _pc != null && !_disposed && !_remoteDescriptionSet) {
                await _pc!.setRemoteDescription(
                  RTCSessionDescription(dec['sdp']?.toString(), dec['type']?.toString()),
                );
                _remoteDescriptionSet = true;
                for (final c in _pendingRemoteCandidates) {
                  await _pc!.addCandidate(c);
                }
                _pendingRemoteCandidates.clear();
              }
            } finally {
              settingRemoteDescription = false;
            }
          }
        } catch (_) {}
      }, onError: (_) {});

      _listenRemoteCandidates(callRef.child('answerCandidates'));
    } catch (e) {
      await hangUp(updateDatabase: false);
      error = 'WebRTC ulanish xatosi: $e';
      if (!_disposed) notifyListeners();
    }
  }

  /// Callee accepts an incoming encrypted WebRTC call.
  Future<void> answerIncomingCall({
    required String callId,
    required String myUserId,
    required String partnerId,
    required bool video,
  }) async {
    await hangUp(updateDatabase: false);
    _activeCallId = callId;
    _myUserId = myUserId;
    _partnerId = partnerId;
    error = null;
    _remoteDescriptionSet = false;
    _pendingRemoteCandidates.clear();

    try {
      final callRef = _rtdb.ref('calls/$callId');
      final snap = await callRef.get();
      if (!snap.exists || snap.value is! Map) {
        error = 'Qo‘ng‘iroq topilmadi';
        if (!_disposed) notifyListeners();
        return;
      }
      final data = Map<String, dynamic>.from(snap.value as Map);
      final offerDec = await _decryptJson(data['offerEnc']?.toString());
      if (offerDec == null) {
        error = 'Shifrlangan SDP taklifni ochib bo‘lmadi';
        if (!_disposed) notifyListeners();
        return;
      }

      await _ensureRenderers();
      await _openLocalMedia(video: video);

      _pc = await _createPeerConnection(
        callRef: callRef,
        localIceNode: 'answerCandidates',
      );

      await _pc!.setRemoteDescription(
        RTCSessionDescription(offerDec['sdp']?.toString(), offerDec['type']?.toString()),
      );
      _remoteDescriptionSet = true;

      final answer = await _pc!.createAnswer({
        'offerToReceiveAudio': true,
        'offerToReceiveVideo': video,
      });
      await _pc!.setLocalDescription(answer);

      final encryptedAnswer = await _encryptJson({
        'type': answer.type,
        'sdp': answer.sdp,
      });

      await callRef.update({
        'status': 'connected',
        'answerEnc': encryptedAnswer,
        'connectedAt': ServerValue.timestamp,
      });
      await _rtdb.ref('userCalls/$myUserId/$callId/status').set('connected');

      _callSub = callRef.child('status').onValue.listen((ev) {
        if (_disposed) return;
        final st = (ev.snapshot.value ?? '').toString();
        if (st == 'ended' || st == 'declined') {
          onRemoteEnded?.call();
        }
      }, onError: (_) {});

      _listenRemoteCandidates(callRef.child('offerCandidates'));
    } catch (e) {
      await hangUp(updateDatabase: false);
      error = 'Qo‘ng‘iroqni qabul qilib bo‘lmadi: $e';
      if (!_disposed) notifyListeners();
    }
  }

  void _listenRemoteCandidates(DatabaseReference ref) {
    _remoteIceSub?.cancel();
    _remoteIceSub = ref.onChildAdded.listen((ev) async {
      if (_disposed) return;
      final val = ev.snapshot.value;
      if (val is! Map) return;
      final dec = await _decryptJson(val['enc']?.toString());
      if (dec == null) return;
      final candidate = RTCIceCandidate(
        dec['candidate']?.toString(),
        dec['sdpMid']?.toString(),
        (dec['sdpMLineIndex'] as num?)?.toInt(),
      );
      if (_remoteDescriptionSet && _pc != null) {
        try {
          await _pc!.addCandidate(candidate);
        } catch (_) {}
      } else {
        _pendingRemoteCandidates.add(candidate);
      }
    }, onError: (_) {});
  }

  void setMicEnabled(bool enabled) {
    for (final track in _localStream?.getAudioTracks() ?? const <MediaStreamTrack>[]) {
      track.enabled = enabled;
    }
  }

  void setCameraEnabled(bool enabled) {
    for (final track in _localStream?.getVideoTracks() ?? const <MediaStreamTrack>[]) {
      track.enabled = enabled;
    }
    hasLocalVideo = enabled;
    if (!_disposed) notifyListeners();
  }

  Future<void> switchCamera() async {
    final tracks = _localStream?.getVideoTracks() ?? const <MediaStreamTrack>[];
    if (tracks.isEmpty) return;
    try {
      await Helper.switchCamera(tracks.first);
      isFrontCamera = !isFrontCamera;
      if (!_disposed) notifyListeners();
    } catch (_) {}
  }

  Future<void> hangUp({bool updateDatabase = true, String status = 'ended'}) async {
    final cid = _activeCallId;
    final myId = _myUserId;
    final pId = _partnerId;
    _activeCallId = null;

    await _callSub?.cancel();
    _callSub = null;
    await _remoteIceSub?.cancel();
    _remoteIceSub = null;

    if (updateDatabase && cid != null && cid.isNotEmpty) {
      try {
        await _rtdb.ref('calls/$cid').update({
          'status': status,
          'endedAt': ServerValue.timestamp,
        });
        if (myId != null) await _rtdb.ref('userCalls/$myId/$cid').remove();
        if (pId != null) await _rtdb.ref('userCalls/$pId/$cid').remove();
      } catch (_) {}
    }

    try {
      for (final t in _localStream?.getTracks() ?? const <MediaStreamTrack>[]) {
        await t.stop();
      }
      await _localStream?.dispose();
    } catch (_) {}
    _localStream = null;
    _remoteStream = null;

    try {
      await _pc?.close();
      await _pc?.dispose();
    } catch (_) {}
    _pc = null;
    if (_renderersReady) {
      localRenderer.srcObject = null;
      remoteRenderer.srcObject = null;
    }
    isConnected = false;
    hasRemoteVideo = false;
    hasLocalVideo = false;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(hangUp(updateDatabase: false));
    if (_renderersReady) {
      localRenderer.srcObject = null;
      remoteRenderer.srcObject = null;
      unawaited(localRenderer.dispose());
      unawaited(remoteRenderer.dispose());
    }
    super.dispose();
  }
}
