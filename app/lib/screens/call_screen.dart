import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/app_state.dart';
import '../services/webrtc_call_service.dart';
import '../theme/liquid_glass_theme.dart';

/// Standard, fully transparent mutual Video / Audio Call screen.
/// Camera & microphone NEVER activate until the callee explicitly taps "Qabul qilish",
/// and BOTH participants always see clear live camera/mic indicators and instant off/end controls.
///
/// Video calls stream low-latency foreground camera frames over the existing encrypted
/// WebSocket channel (relayed only between paired users). Camera capture stops instantly
/// when the call ends, camera is toggled off, or the app leaves the foreground.
class CallScreen extends StatefulWidget {
  final UserModel partner;
  final String callId;
  final bool isVideo;
  final bool isIncoming;

  const CallScreen({
    super.key,
    required this.partner,
    required this.callId,
    required this.isVideo,
    required this.isIncoming,
  });

  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> with WidgetsBindingObserver {
  late bool _accepted;
  late bool _cameraOn;
  bool _micOn = true;
  int _elapsedSec = 0;
  Timer? _timer;
  Timer? _frameTimer;

  CameraController? _cameraController;
  List<CameraDescription> _cameras = const [];
  int _selectedCameraIndex = 0;
  bool _initializingCamera = false;
  bool _capturingFrame = false;
  bool _isForeground = true;
  bool _startingVideo = false;
  String? _cameraError;

  // 100% Firebase mode -> End-to-End Encrypted WebRTC (DTLS-SRTP + POMEB1 signaling, zero relay latency)
  WebRtcCallService? _webrtc;
  bool _useWebRtc = false;
  bool _closed = false;

  void _closeOnce(AppState state) {
    if (_closed) return;
    _closed = true;
    state.clearActiveCall();
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _accepted = !widget.isIncoming;
    _cameraOn = widget.isVideo;
    final state = context.read<AppState>();
    _useWebRtc = state.useFirebaseOnly;
    if (_useWebRtc) {
      _webrtc = WebRtcCallService()
        ..addListener(() {
          if (mounted) setState(() {});
        })
        ..onRemoteEnded = () {
          if (mounted) {
            _closeOnce(state);
          }
        };
      if (!widget.isIncoming && state.currentUser != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _closed) return;
          state.startCall(widget.partner.id, callId: widget.callId, video: widget.isVideo);
          unawaited(
            _webrtc!.startOutgoingCall(
              callId: widget.callId,
              myUserId: state.currentUser!.id,
              myDisplayName: state.currentUser!.displayName,
              partnerId: widget.partner.id,
              video: widget.isVideo,
            ),
          );
        });
      }
    } else if (!widget.isIncoming) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _closed) return;
        state.startCall(widget.partner.id, callId: widget.callId, video: widget.isVideo);
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _frameTimer?.cancel();
    _webrtc?.dispose();
    final ctrl = _cameraController;
    _cameraController = null;
    if (ctrl != null) {
      ctrl.dispose().catchError((_) {});
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final nowForeground = state == AppLifecycleState.resumed;
    _isForeground = nowForeground;
    // Privacy: immediately stop camera capture when app leaves the foreground (non-WebRTC fallback only).
    if (!_useWebRtc) {
      if (!nowForeground && (_cameraController != null || _frameTimer != null)) {
        _disposeCamera();
      } else if (nowForeground && _accepted && _cameraOn && widget.isVideo) {
        _maybeStartVideo();
      }
    }
  }

  void _startCallTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _elapsedSec++);
    });
  }

  String _formatDuration(int sec) {
    final m = (sec ~/ 60).toString().padLeft(2, '0');
    final s = (sec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  void _acceptIncoming() {
    final state = context.read<AppState>();
    state.acceptIncomingCall(
      partnerId: widget.partner.id,
      callId: widget.callId,
      video: widget.isVideo,
    );
    setState(() {
      _accepted = true;
      _cameraOn = widget.isVideo;
    });
    _startCallTimer();
    if (_useWebRtc && _webrtc != null && state.currentUser != null) {
      unawaited(
        _webrtc!.answerIncomingCall(
          callId: widget.callId,
          myUserId: state.currentUser!.id,
          partnerId: widget.partner.id,
          video: widget.isVideo,
        ),
      );
    } else {
      _maybeStartVideo();
    }
  }

  Future<void> _declineOrEnd() async {
    if (_closed) return;
    _closed = true;
    final state = context.read<AppState>();
    _frameTimer?.cancel();
    await _disposeCamera();
    if (_useWebRtc && _webrtc != null) {
      await _webrtc!.hangUp(status: (!_accepted && widget.isIncoming) ? 'declined' : 'ended');
    }
    if (!_accepted && widget.isIncoming) {
      state.declineIncomingCall(partnerId: widget.partner.id, callId: widget.callId);
    } else {
      state.endActiveCall(partnerId: widget.partner.id, callId: widget.callId);
    }
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _disposeCamera() async {
    _frameTimer?.cancel();
    _frameTimer = null;
    final ctrl = _cameraController;
    _cameraController = null;
    if (ctrl != null) {
      try {
        await ctrl.dispose();
      } catch (_) {}
    }
    if (mounted) setState(() {});
  }

  /// Starts foreground camera capture ONLY after the call is connected and video is enabled.
  Future<void> _maybeStartVideo() async {
    if (!widget.isVideo ||
        !_accepted ||
        !_cameraOn ||
        !_isForeground ||
        _startingVideo ||
        !mounted) {
      return;
    }
    final call = context.read<AppState>().activeCall;
    if (call == null || call.callId != widget.callId || call.status != 'connected') return;
    if (_cameraController?.value.isInitialized == true && _frameTimer != null) return;

    _startingVideo = true;
    setState(() => _cameraError = null);

    try {
      if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
        final perm = await Permission.camera.request();
        if (!perm.isGranted) {
          if (mounted) {
            setState(() => _cameraError = 'Kamera ruxsati berilmadi');
          }
          return;
        }
      }

      final cameras = _cameras.isNotEmpty ? _cameras : await availableCameras();
      if (cameras.isEmpty) {
        if (mounted) setState(() => _cameraError = 'Qurilmada kamera topilmadi');
        return;
      }
      _cameras = cameras;
      final frontIdx = cameras.indexWhere((c) => c.lensDirection == CameraLensDirection.front);
      _selectedCameraIndex = frontIdx >= 0 ? frontIdx : 0;

      final ctrl = CameraController(
        cameras[_selectedCameraIndex],
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.jpeg,
      );
      await ctrl.initialize();
      if (!mounted || !_isForeground || !_accepted || !_cameraOn) {
        await ctrl.dispose();
        return;
      }
      _cameraController = ctrl;
      if (mounted) setState(() {});
      _startFrameStreaming();
    } catch (e) {
      if (mounted) {
        setState(() => _cameraError = 'Kamerani ishga tushirib bo‘lmadi: $e');
      }
    } finally {
      _startingVideo = false;
    }
  }

  void _startFrameStreaming() {
    _frameTimer?.cancel();
    _frameTimer = Timer.periodic(const Duration(milliseconds: 800), (_) async {
      if (!mounted ||
          !_isForeground ||
          !_accepted ||
          !_cameraOn ||
          _capturingFrame) {
        return;
      }
      final ctrl = _cameraController;
      if (ctrl == null ||
          !ctrl.value.isInitialized ||
          ctrl.value.isTakingPicture ||
          _initializingCamera) {
        return;
      }

      _capturingFrame = true;
      try {
        final xfile = await ctrl.takePicture();
        final bytes = await xfile.readAsBytes();
        if (!kIsWeb) {
          try {
            final f = File(xfile.path);
            if (await f.exists()) await f.delete();
          } catch (_) {}
        }
        if (mounted && _isForeground && _accepted && _cameraOn && bytes.length <= 750000) {
          context.read<AppState>().sendCallFrame(
                partnerId: widget.partner.id,
                callId: widget.callId,
                jpegBytes: bytes,
              );
        }
      } catch (_) {
        // Ignore transient camera capture errors (switching/stopping)
      } finally {
        _capturingFrame = false;
      }
    });
  }

  Future<void> _toggleCamera() async {
    setState(() {
      _cameraOn = !_cameraOn;
      if (_cameraOn) _cameraError = null;
    });
    if (_useWebRtc && _webrtc != null) {
      _webrtc!.setCameraEnabled(_cameraOn);
      return;
    }
    if (_cameraOn) {
      await _maybeStartVideo();
    } else {
      await _disposeCamera();
    }
  }

  Future<void> _switchCamera() async {
    if (_useWebRtc && _webrtc != null) {
      await _webrtc!.switchCamera();
      return;
    }
    if (_cameras.length < 2 || !_cameraOn) return;
    _initializingCamera = true;
    await _disposeCamera();
    _selectedCameraIndex = (_selectedCameraIndex + 1) % _cameras.length;
    final ctrl = CameraController(
      _cameras[_selectedCameraIndex],
      ResolutionPreset.medium,
      enableAudio: false,
      imageFormatGroup: ImageFormatGroup.jpeg,
    );
    try {
      await ctrl.initialize();
      if (!mounted || !_isForeground || !_cameraOn) {
        await ctrl.dispose();
        return;
      }
      _cameraController = ctrl;
      _startFrameStreaming();
    } catch (_) {
    } finally {
      _initializingCamera = false;
      if (mounted) setState(() {});
    }
  }

  bool _partnerVideoFresh(ActiveCallState? call) {
    final at = call?.latestPartnerFrameAt;
    return call?.latestPartnerFrameBytes != null &&
        at != null &&
        DateTime.now().difference(at).inSeconds < 8;
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final callState = state.activeCall;
    final isConnected = _useWebRtc
        ? (_webrtc?.isConnected == true || callState?.status == 'connected')
        : (callState?.status == 'connected');

    if (isConnected && _timer == null) {
      _startCallTimer();
    }
    if (!_useWebRtc &&
        isConnected &&
        widget.isVideo &&
        _cameraOn &&
        _frameTimer == null &&
        _cameraError == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _maybeStartVideo();
      });
    }
    if (!_closed &&
        callState != null &&
        callState.callId == widget.callId &&
        (callState.status == 'ended' || callState.status == 'declined')) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _closeOnce(state);
      });
    }

    final statusText = widget.isIncoming && !_accepted
        ? (widget.isVideo
            ? 'Kiruvchi VIDEO qo‘ng‘iroq...\nKamera va mikrofon faqat siz "Qabul qilish" ni bosganingizdan keyin yoqiladi.'
            : 'Kiruvchi AUDIO qo‘ng‘iroq...\nMikrofon faqat siz "Qabul qilish" ni bosganingizdan keyin yoqiladi.')
        : isConnected
            ? 'Jonli aloqa • ${_formatDuration(_elapsedSec)}'
            : 'Sherigingiz qabul qilishini kutilmoqda...';

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          unawaited(_declineOrEnd());
        }
      },
      child: Scaffold(
      backgroundColor: Colors.black,
      body: LiquidGlassBackdrop(
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                child: _buildPrivacyBanner(isConnected),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: isConnected && widget.isVideo
                      ? _buildVideoArea(callState)
                      : _buildVoiceArea(statusText),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                child: _buildControls(isConnected),
              ),
            ],
          ),
        ),
      ),
    ),
    );
  }

  Widget _buildPrivacyBanner(bool isConnected) {
    return LiquidGlassSurface(
      borderRadius: 18,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            _cameraOn && isConnected
                ? CupertinoIcons.videocam_fill
                : CupertinoIcons.mic_fill,
            color: isConnected ? const Color(0xFF30D158) : const Color(0xFFFF9F0A),
            size: 18,
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              isConnected
                  ? 'OCHIQ ALOQA: Kamera ${_cameraOn ? 'YOQILGAN' : 'O‘CHIQ'} • Mikrofon ${_micOn ? 'YOQILGAN' : 'O‘CHIQ'}'
                  : 'Ikkala tomon roziligi bilan ochiq qo‘ng‘iroq',
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildVideoArea(ActiveCallState? call) {
    if (_useWebRtc && _webrtc != null) {
      final rtc = _webrtc!;
      return ClipRRect(
        borderRadius: BorderRadius.circular(26),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Container(color: const Color(0xFF150A16)),
            if (rtc.hasRemoteVideo)
              RTCVideoView(rtc.remoteRenderer, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover)
            else if (rtc.hasLocalVideo)
              RTCVideoView(rtc.localRenderer, mirror: rtc.isFrontCamera, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover),
            if (rtc.hasLocalVideo && rtc.hasRemoteVideo)
              Positioned(
                top: 12,
                right: 12,
                child: Container(
                  width: 96,
                  height: 132,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.55), width: 1.2),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: RTCVideoView(
                    rtc.localRenderer,
                    mirror: rtc.isFrontCamera,
                    objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                  ),
                ),
              ),
            Positioned(
              left: 12,
              bottom: 12,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '${rtc.connectionStateLabel} • ${_formatDuration(_elapsedSec)}',
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 11.5),
                ),
              ),
            ),
          ],
        ),
      );
    }

    final partnerFrame = _partnerVideoFresh(call) ? call?.latestPartnerFrameBytes : null;
    final localReady = _cameraOn && _cameraController?.value.isInitialized == true;

    return ClipRRect(
      borderRadius: BorderRadius.circular(26),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Container(color: const Color(0xFF150A16)),
          if (partnerFrame != null)
            Image.memory(
              partnerFrame,
              fit: BoxFit.cover,
              gaplessPlayback: true,
            )
          else if (localReady)
            _cameraPreview()
          else
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  UserAvatar(
                    initials: widget.partner.initials,
                    colorHex: widget.partner.avatarColor,
                    size: 108,
                    online: true,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    widget.partner.displayName,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 24,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'Jonli video tasvir kutilmoqda...\nKamera faqat oldi ekranda ishlaydi.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white70, fontSize: 13.5, height: 1.4),
                  ),
                  if (_cameraError != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      _cameraError!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.orangeAccent, fontSize: 12.5),
                    ),
                  ],
                ],
              ),
            ),
          // Soft top/bottom gradients for control legibility
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x66000000), Color(0x00000000), Color(0x66000000)],
                stops: [0.0, 0.5, 1.0],
              ),
            ),
          ),
          // Local self-preview (picture-in-picture)
          if (localReady && partnerFrame != null)
            Positioned(
              top: 12,
              right: 12,
              child: Container(
                width: 96,
                height: 132,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.white.withValues(alpha: 0.55), width: 1.2),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.4),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                clipBehavior: Clip.antiAlias,
                child: _cameraPreview(fit: BoxFit.cover),
              ),
            ),
          Positioned(
            left: 12,
            bottom: 12,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.black54,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                partnerFrame != null ? widget.partner.displayName : 'Sizning kamerangiz',
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 12),
              ),
            ),
          ),
          if (partnerFrame == null && !_cameraOn)
            Positioned(
              right: 12,
              top: 12,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Text(
                  'Kamera o‘chirilgan',
                  style: TextStyle(color: Colors.white70, fontSize: 11.5),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _cameraPreview({BoxFit fit = BoxFit.cover}) {
    final ctrl = _cameraController;
    if (ctrl == null || !ctrl.value.isInitialized) {
      return const ColoredBox(
        color: Color(0xFF22101F),
        child: Center(child: CircularProgressIndicator(color: Colors.white38, strokeWidth: 2)),
      );
    }
    return FittedBox(
      fit: fit,
      clipBehavior: Clip.hardEdge,
      child: SizedBox(
        width: ctrl.value.previewSize?.height ?? 480,
        height: ctrl.value.previewSize?.width ?? 640,
        child: CameraPreview(ctrl),
      ),
    );
  }

  Widget _buildVoiceArea(String statusText) {
    return Column(
      children: [
        const Spacer(),
        UserAvatar(
          initials: widget.partner.initials,
          colorHex: widget.partner.avatarColor,
          size: 112,
          online: true,
        ),
        const SizedBox(height: 18),
        Text(
          widget.partner.displayName,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 28,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          statusText,
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: Colors.white70,
            fontSize: 14.5,
            height: 1.4,
          ),
        ),
        const Spacer(),
      ],
    );
  }

  Widget _buildControls(bool isConnected) {
    if (widget.isIncoming && !_accepted) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          _circleAction(
            icon: Icons.call_end_rounded,
            label: 'Rad etish',
            color: Colors.redAccent,
            onTap: _declineOrEnd,
          ),
          _circleAction(
            icon: widget.isVideo ? Icons.videocam_rounded : Icons.call_rounded,
            label: 'Qabul qilish',
            color: const Color(0xFF30D158),
            onTap: _acceptIncoming,
          ),
        ],
      );
    }

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        _circleAction(
          icon: _micOn ? Icons.mic_rounded : Icons.mic_off_rounded,
          label: _micOn ? 'Mikrofon' : 'O‘chiq',
          color: _micOn ? Colors.white24 : Colors.orangeAccent,
          onTap: () {
            setState(() => _micOn = !_micOn);
            if (_useWebRtc) _webrtc?.setMicEnabled(_micOn);
          },
        ),
        if (widget.isVideo) ...[
          _circleAction(
            icon: _cameraOn ? Icons.videocam_rounded : Icons.videocam_off_rounded,
            label: _cameraOn ? 'Kamera' : 'O‘chiq',
            color: _cameraOn ? Colors.white24 : Colors.orangeAccent,
            onTap: _toggleCamera,
          ),
          if (isConnected && _cameraOn && (_useWebRtc || _cameras.length > 1))
            _circleAction(
              icon: Icons.cameraswitch_rounded,
              label: 'Almashtirish',
              color: Colors.white24,
              onTap: _switchCamera,
            ),
        ],
        _circleAction(
          icon: Icons.call_end_rounded,
          label: 'Tugatish',
          color: Colors.redAccent,
          onTap: _declineOrEnd,
        ),
      ],
    );
  }

  Widget _circleAction({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(34),
          child: Container(
            width: 66,
            height: 66,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: color,
            ),
            child: Icon(icon, color: Colors.white, size: 30),
          ),
        ),
        const SizedBox(height: 8),
        Text(label, style: const TextStyle(color: Colors.white, fontSize: 12.5)),
      ],
    );
  }
}
