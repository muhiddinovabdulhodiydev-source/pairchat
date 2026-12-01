import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';
import 'package:record/record.dart';

import '../models/models.dart';
import '../services/app_state.dart';
import '../services/pcm_audio_player.dart';
import '../theme/liquid_glass_theme.dart';

/// Foreground-only, consent-based live camera screen.
///
/// Privacy & safety guarantees:
/// 1. Background camera is STRICTLY DISABLED: if the app leaves foreground
///    (`AppLifecycleState != resumed`), the camera immediately stops and disposes.
/// 2. The receiver's camera NEVER initializes until they explicitly tap "Ruxsat berish"
///    or previously granted a time-limited (15-day) consent that is still active.
/// 3. Clear, unmistakable live camera indicators and instant "To‘xtatish" button are always visible.
class CameraRequestScreen extends StatefulWidget {
  final UserModel partner;
  final String sessionId;
  final bool isIncomingRequest;
  final bool autoApproved;

  const CameraRequestScreen({
    super.key,
    required this.partner,
    required this.sessionId,
    required this.isIncomingRequest,
    this.autoApproved = false,
  });

  @override
  State<CameraRequestScreen> createState() => _CameraRequestScreenState();
}

class _CameraRequestScreenState extends State<CameraRequestScreen> with WidgetsBindingObserver {
  CameraController? _cameraController;
  List<CameraDescription> _cameras = const [];
  int _selectedCameraIndex = 0;

  bool _approved = false;
  bool _initializingCamera = false;
  bool _paused = false;
  bool _capturingFrame = false;
  bool _isForeground = true;
  bool _closed = false;
  String? _cameraError;

  final AudioRecorder _audioRecorder = AudioRecorder();
  final BytesBuilder _audioBuffer = BytesBuilder(copy: false);
  StreamSubscription<Uint8List>? _audioMicSub;
  StreamSubscription<Uint8List>? _audioPlaybackSub;
  StreamSubscription<(String, String)>? _switchSub;
  final PcmAudioPlayer _audioPlayer = PcmAudioPlayer();
  bool _micAllowed = false;
  bool _audioStreaming = false;
  bool _audioStarting = false;
  bool _remoteAudioReceived = false;
  String _requestedLens = 'front';

  Timer? _frameTimer;
  Timer? _elapsedTimer;
  int _elapsedSec = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _isForeground = WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (!widget.isIncomingRequest) {
      _audioPlaybackSub = context.read<AppState>().cameraAudioFrames.listen((bytes) {
        if (!_remoteAudioReceived) {
          _remoteAudioReceived = true;
          if (mounted) setState(() {});
        }
        _audioPlayer.feed(bytes);
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        context.read<AppState>().requestPartnerCamera(
              widget.partner.id,
              sessionId: widget.sessionId,
            );
      });
    } else {
      _switchSub = context.read<AppState>().cameraSwitchCommands.listen((cmd) {
        if (!mounted || _closed) return;
        if (cmd.$1 != widget.sessionId) return;
        _switchCameraTo(cmd.$2, remote: true);
      });
    }
    if (widget.isIncomingRequest && widget.autoApproved) {
      // Consent was granted earlier: auto-connect, but ONLY while the app is
      // in the foreground. The screen itself is an unmistakable live indicator.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_isForeground) return;
        _approveAndStartCamera(notifyServer: false);
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final nowForeground = state == AppLifecycleState.resumed;
    _isForeground = nowForeground;
    // STRICT NO-BACKGROUND ENFORCEMENT:
    // As soon as the app leaves foreground (minimized, screen locked, switched app),
    // immediately turn off & dispose the camera and stop the session!
    if (!nowForeground && widget.isIncomingRequest && (_approved || _cameraController != null)) {
      _stopAndClose(reason: 'app_backgrounded');
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _frameTimer?.cancel();
    _elapsedTimer?.cancel();
    _audioMicSub?.cancel();
    _audioPlaybackSub?.cancel();
    _switchSub?.cancel();
    unawaited(_shutdownAudio());
    unawaited(_audioPlayer.stop());
    _disposeCameraOnly();
    super.dispose();
  }

  Future<void> _shutdownAudio() async {
    await _stopAudioStreaming();
    try {
      await _audioRecorder.dispose();
    } catch (_) {}
  }

  Future<void> _disposeCameraOnly() async {
    final ctrl = _cameraController;
    _cameraController = null;
    if (ctrl != null) {
      try {
        await ctrl.dispose();
      } catch (_) {}
    }
  }

  void _startElapsedTimer() {
    _elapsedTimer?.cancel();
    _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _elapsedSec++);
    });
  }

  String _formatDuration(int sec) {
    final m = (sec ~/ 60).toString().padLeft(2, '0');
    final s = (sec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  /// Called when the target user taps "Ruxsat berish" or when an active
  /// time-limited consent auto-starts the session (notifyServer: false).
  Future<void> _approveAndStartCamera({
    bool grantConsent = false,
    bool notifyServer = true,
  }) async {
    if (_initializingCamera || _approved || !_isForeground) return;
    setState(() {
      _initializingCamera = true;
      _cameraError = null;
    });

    try {
      // Request OS camera + microphone permissions on mobile platforms.
      // The 15-day consent dialog explicitly warns about both.
      _micAllowed = false;
      if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
        final permStatus = await Permission.camera.request();
        if (!permStatus.isGranted) {
          if (mounted) {
            setState(() {
              _initializingCamera = false;
              _cameraError = 'Kamera ruxsati berilmadi. Sozlamalardan kamera ruxsatini yoqing.';
            });
          }
          return;
        }
        final micStatus = await Permission.microphone.request();
        _micAllowed = micStatus.isGranted;
      }

      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        if (mounted) {
          setState(() {
            _initializingCamera = false;
            _cameraError = 'Qurilmada kamera topilmadi.';
          });
        }
        return;
      }

      _cameras = cameras;
      final frontIdx = cameras.indexWhere((c) => c.lensDirection == CameraLensDirection.front);
      _selectedCameraIndex = frontIdx >= 0 ? frontIdx : 0;

      await _initControllerForIndex(_selectedCameraIndex);

      if (!mounted || !_isForeground) {
        await _disposeCameraOnly();
        return;
      }

      final state = context.read<AppState>();
      if (grantConsent) {
        try {
          await state.grantCameraConsent(widget.partner.id, days: 15);
        } catch (_) {
          // Camera still works for this session even if saving consent fails.
        }
      }
      if (notifyServer) {
        state.approveCameraRequest(
          partnerId: widget.partner.id,
          sessionId: widget.sessionId,
        );
      }

      setState(() {
        _approved = true;
        _initializingCamera = false;
      });

      _startElapsedTimer();
      _startForegroundFrameStreaming();
      _startAudioStreaming();
    } catch (e) {
      await _disposeCameraOnly();
      if (mounted) {
        setState(() {
          _initializingCamera = false;
          _cameraError = 'Kamerani ishga tushirib bo‘lmadi: $e';
        });
      }
    }
  }

  Future<void> _initControllerForIndex(int index) async {
    await _disposeCameraOnly();
    final ctrl = CameraController(
      _cameras[index],
      ResolutionPreset.medium,
      enableAudio: false,
      imageFormatGroup: ImageFormatGroup.jpeg,
    );
    await ctrl.initialize();
    if (!mounted || !_isForeground) {
      await ctrl.dispose();
      return;
    }
    _cameraController = ctrl;
  }

  Future<void> _switchCameraTo(String? lens, {bool remote = false}) async {
    if (_initializingCamera || !_approved || _closed) return;
    if (_cameras.length < 2) {
      if (remote && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Qurilmada ikkinchi kamera yo‘q')),
        );
      }
      return;
    }
    var targetIndex = -1;
    if (lens != null) {
      final wanted = lens == 'back' ? CameraLensDirection.back : CameraLensDirection.front;
      targetIndex = _cameras.indexWhere((c) => c.lensDirection == wanted);
      if (targetIndex < 0 || targetIndex == _selectedCameraIndex) {
        if (remote && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(lens == 'back' ? 'Orqa kamera mavjud emas' : 'Oldi kamera mavjud emas'),
            ),
          );
        }
        return;
      }
    }
    _frameTimer?.cancel();
    setState(() => _initializingCamera = true);
    try {
      _selectedCameraIndex =
          targetIndex >= 0 ? targetIndex : (_selectedCameraIndex + 1) % _cameras.length;
      await _initControllerForIndex(_selectedCameraIndex);
      if (mounted && _approved && _isForeground) {
        setState(() => _initializingCamera = false);
        _startForegroundFrameStreaming();
        if (remote) {
          final isBack = _cameras[_selectedCameraIndex].lensDirection == CameraLensDirection.back;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Sherigingiz ${isBack ? 'orqa' : 'oldi'} kamerani yoqdi. '
                'Istagan payt "To‘xtatish" bilan o‘chirasiz.',
              ),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _initializingCamera = false;
          _cameraError = 'Kamerani almashtirib bo‘lmadi: $e';
        });
      }
    }
  }

  void _togglePause() {
    setState(() => _paused = !_paused);
    if (_paused) {
      unawaited(_stopAudioStreaming());
    } else {
      _startAudioStreaming();
    }
  }

  void _requestRemoteLens() {
    final next = _requestedLens == 'front' ? 'back' : 'front';
    setState(() => _requestedLens = next);
    context.read<AppState>().sendCameraSwitch(
          partnerId: widget.partner.id,
          sessionId: widget.sessionId,
          lens: next,
        );
  }

  /// Streams foreground-only PCM16 microphone audio to the requester.
  /// The stream never touches disk and stops the instant the app leaves foreground.
  Future<void> _startAudioStreaming() async {
    if (_audioStreaming || _audioStarting || _closed || !_approved || _paused || !_isForeground) {
      return;
    }
    if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS)) return;
    if (!_micAllowed) return;
    _audioStarting = true;
    try {
      final stream = await _audioRecorder.startStream(const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: 16000,
        numChannels: 1,
        autoGain: true,
        echoCancel: true,
        noiseSuppress: true,
        streamBufferSize: 3200,
      ));
      if (!_audioStarting ||
          _closed ||
          !_approved ||
          _paused ||
          !_isForeground ||
          !mounted) {
        try {
          await _audioRecorder.stop();
        } catch (_) {}
        return;
      }
      _audioStreaming = true;
      _audioMicSub = stream.listen(_handleMicChunk, onError: (_) {});
    } catch (e) {
      _audioStreaming = false;
      if (mounted) {
        setState(() => _cameraError = 'Mikrofonni yoqib bo‘lmadi: $e');
      }
    } finally {
      _audioStarting = false;
    }
  }

  Future<void> _stopAudioStreaming() async {
    _audioStarting = false;
    _audioStreaming = false;
    _audioBuffer.clear();
    await _audioMicSub?.cancel();
    _audioMicSub = null;
    try {
      await _audioRecorder.stop();
    } catch (_) {}
  }

  void _handleMicChunk(Uint8List data) {
    if (!mounted ||
        _closed ||
        !_approved ||
        _paused ||
        !_isForeground ||
        !_audioStreaming ||
        data.isEmpty) {
      return;
    }
    _audioBuffer.add(data);
    if (_audioBuffer.length < 3200) return;
    final bytes = _audioBuffer.takeBytes();
    final state = context.read<AppState>();
    for (var i = 0; i < bytes.length; i += 6000) {
      final end = (i + 6000 < bytes.length) ? i + 6000 : bytes.length;
      state.sendCameraAudio(
        sessionId: widget.sessionId,
        pcmBytes: Uint8List.sublistView(bytes, i, end),
      );
    }
  }

  void _startForegroundFrameStreaming() {
    _frameTimer?.cancel();
    _frameTimer = Timer.periodic(const Duration(milliseconds: 800), (_) async {
      if (!mounted ||
          !_isForeground ||
          !_approved ||
          _paused ||
          _capturingFrame ||
          _initializingCamera) {
        return;
      }
      final ctrl = _cameraController;
      if (ctrl == null || !ctrl.value.isInitialized || ctrl.value.isTakingPicture) return;

      _capturingFrame = true;
      try {
        final xfile = await ctrl.takePicture();
        final bytes = await xfile.readAsBytes();
        // Delete temp capture file immediately so nothing remains on disk
        if (!kIsWeb) {
          try {
            final f = File(xfile.path);
            if (await f.exists()) await f.delete();
          } catch (_) {}
        }
        if (mounted && _isForeground && _approved && !_paused && bytes.length <= 600000) {
          context.read<AppState>().sendCameraFrame(
                sessionId: widget.sessionId,
                jpegBytes: bytes,
              );
        }
      } catch (_) {
        // Ignore transient capture errors while switching/stopping
      } finally {
        _capturingFrame = false;
      }
    });
  }

  void _declineRequest() {
    if (_closed) return;
    _closed = true;
    context.read<AppState>().declineCameraRequest(
          partnerId: widget.partner.id,
          sessionId: widget.sessionId,
        );
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _revokeConsentAndClose() async {
    if (_closed) return;
    _closed = true;
    _frameTimer?.cancel();
    _elapsedTimer?.cancel();
    final state = context.read<AppState>();
    final navigator = Navigator.of(context);
    await _stopAudioStreaming();
    await _audioPlayer.stop();
    await _disposeCameraOnly();
    try {
      await state.revokeCameraConsent(widget.partner.id);
    } catch (_) {}
    state.stopCameraSession(
      partnerId: widget.partner.id,
      sessionId: widget.sessionId,
      reason: 'consent_revoked',
    );
    if (mounted) navigator.pop();
  }

  Future<void> _stopAndClose({String reason = 'user_stopped'}) async {
    if (_closed) return;
    _closed = true;
    _frameTimer?.cancel();
    _elapsedTimer?.cancel();
    await _stopAudioStreaming();
    await _audioPlayer.stop();
    await _disposeCameraOnly();
    if (mounted) {
      context.read<AppState>().stopCameraSession(
            partnerId: widget.partner.id,
            sessionId: widget.sessionId,
            reason: reason,
          );
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final session = state.cameraSession;

    if (!widget.isIncomingRequest &&
        session != null &&
        session.sessionId == widget.sessionId &&
        session.status == 'approved' &&
        _elapsedTimer == null) {
      _startElapsedTimer();
    }

    if (!_closed &&
        session != null &&
        session.sessionId == widget.sessionId &&
        (session.status == 'declined' || session.status == 'stopped')) {
      _closed = true;
      final declined = session.status == 'declined';
      final reason = session.stopReason;
      final messenger = ScaffoldMessenger.of(context);
      final navigator = Navigator.of(context);
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        _frameTimer?.cancel();
        _elapsedTimer?.cancel();
        await _stopAudioStreaming();
        await _audioPlayer.stop();
        await _disposeCameraOnly();
        if (!mounted) return;
        state.clearCameraSession();
        final msg = declined
            ? '${widget.partner.displayName} kamera so‘rovini rad etdi'
            : reason == 'app_backgrounded'
                ? 'Ilova orqa fonga o‘tgani uchun kamera avtomatik o‘chirildi'
                : 'Kamera seansi yakunlandi';
        messenger.showSnackBar(SnackBar(content: Text(msg)));
        navigator.pop();
      });
    }

    final isApprovedView = widget.isIncomingRequest
        ? _approved
        : (session?.sessionId == widget.sessionId && session?.status == 'approved');

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          if (widget.isIncomingRequest && !_approved) {
            _declineRequest();
          } else {
            _stopAndClose();
          }
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: LiquidGlassBackdrop(
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                children: [
                  _buildTopStatusBanner(isApprovedView),
                  const SizedBox(height: 16),
                  Expanded(
                    child: widget.isIncomingRequest
                        ? _buildReceiverBody()
                        : _buildRequesterBody(session),
                  ),
                  const SizedBox(height: 16),
                  _buildBottomControls(isApprovedView),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTopStatusBanner(bool isApprovedView) {
    final badgeColor = isApprovedView
        ? (_paused ? const Color(0xFFFF9F0A) : const Color(0xFFFF3B30))
        : const Color(0xFF30D158);
    final autoNote = widget.autoApproved ? '15 KUNLIK RUXSAT • ' : '';
    final micNote = _audioStreaming ? ' + MIKROFON' : '';
    final label = widget.isIncomingRequest
        ? (isApprovedView
            ? (_paused
                ? 'KAMERA PAUZADA • ${_formatDuration(_elapsedSec)}'
                : '🔴 KAMERA$micNote YOQILGAN • $autoNote(Faqat oldi ekranda) • ${_formatDuration(_elapsedSec)}')
            : 'ORQA FONDA ISHLAMAYDI • Faqat siz ruxsat bersangiz yoqiladi')
        : (isApprovedView
            ? '🟢 JONLI KAMERA${_remoteAudioReceived ? ' + OVOZ' : ''} • Sherik ruxsati bilan • ${_formatDuration(_elapsedSec)}'
            : 'KAMERA SO‘ROVI • Sherik ruxsati kutilmoqda');

    return LiquidGlassSurface(
      borderRadius: 18,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(shape: BoxShape.circle, color: badgeColor),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildReceiverBody() {
    if (!_approved) {
      return Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              UserAvatar(
                initials: widget.partner.initials,
                colorHex: widget.partner.avatarColor,
                size: 104,
                online: true,
              ),
              const SizedBox(height: 18),
              Text(
                '${widget.partner.displayName} kamera so‘rovi yubordi',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 23,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 12),
              LiquidGlassSurface(
                borderRadius: 20,
                padding: const EdgeInsets.all(16),
                child: Text(
                  widget.autoApproved
                      ? '15 kunlik ruxsat asosida avtomatik ulanish.\n'
                          'Kamera faqat shu ekranda, ilova ochiqligida ishlaydi. '
                          'Ekranda qizil "KAMERA YOQILGAN" belgisi ko‘rinadi va '
                          '"To‘xtatish" bilan istalgan payt o‘chirasiz.'
                      : 'Kamerangiz va mikrofoningiz hozir O‘CHIQ.\n'
                          'Ular orqa fonda ISHLAMAYDI — faqat siz ruxsat berganingizdan keyin shu ekranda, ilova ochiqligida yoqiladi va ilovadan chiqsangiz darhol o‘chadi.\n\n'
                          '"15 kunga ruxsat berish" tanlasangiz, 15 kun davomida sherigingiz kamerangiz va mikrofoningizga har safar so‘ramasdan ulanadi; 15 kundan keyin qayta so‘raladi.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white70, fontSize: 14, height: 1.45),
                ),
              ),
              if (_initializingCamera) ...[
                const SizedBox(height: 18),
                const CircularProgressIndicator(color: Colors.white),
                const SizedBox(height: 8),
                const Text('Kamera tayyorlanmoqda...', style: TextStyle(color: Colors.white70)),
              ],
              if (_cameraError != null) ...[
                const SizedBox(height: 14),
                Text(
                  _cameraError!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.redAccent, fontSize: 13.5),
                ),
              ],
            ],
          ),
        ),
      );
    }

    final ctrl = _cameraController;
    if (_initializingCamera || ctrl == null || !ctrl.value.isInitialized) {
      return const Center(child: CircularProgressIndicator(color: Colors.white));
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_paused)
            Container(
              color: Colors.black87,
              child: const Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(CupertinoIcons.video_camera_solid, color: Colors.orangeAccent, size: 54),
                    SizedBox(height: 10),
                    Text(
                      'Kamera vaqtincha pauzada',
                      style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
              ),
            )
          else
            FittedBox(
              fit: BoxFit.cover,
              child: SizedBox(
                width: ctrl.value.previewSize?.height ?? 480,
                height: ctrl.value.previewSize?.width ?? 640,
                child: CameraPreview(ctrl),
              ),
            ),
          Positioned(
            left: 12,
            bottom: 12,
            right: 12,
            child: LiquidGlassSurface(
              borderRadius: 14,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Text(
                widget.autoApproved
                    ? '${widget.partner.displayName} 15 kunlik ruxsatingiz asosida ${_audioStreaming ? 'kamerangiz va mikrofoningizni' : 'kamerangizni'} ko‘rmoqda • Istalgan payt "To‘xtatish" ni bosing'
                    : '${widget.partner.displayName} hozir ${_audioStreaming ? 'kamerangiz va mikrofoningizni' : 'kamerangizni'} ko‘rmoqda • Istalgan payt "To‘xtatish" ni bosing',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white, fontSize: 12),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRequesterBody(CameraSessionState? session) {
    final isApproved = session?.sessionId == widget.sessionId && session?.status == 'approved';
    final frameBytes = session?.sessionId == widget.sessionId ? session?.latestFrameBytes : null;
    final partnerConsent = context.read<AppState>().partnerCameraGrants[widget.partner.id];
    final consentActive = partnerConsent?.active == true;

    if (!isApproved) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            UserAvatar(
              initials: widget.partner.initials,
              colorHex: widget.partner.avatarColor,
              size: 108,
              online: true,
            ),
            const SizedBox(height: 20),
            Text(
              widget.partner.displayName,
              style: const TextStyle(color: Colors.white, fontSize: 26, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 12),
            const CircularProgressIndicator(color: Color(0xFFFF2D6B)),
            const SizedBox(height: 16),
            Text(
              consentActive
                  ? '15 kunlik ruxsat faol — avtomatik ulanmoqda.\nSherigining ilovasi ochiq bo‘lishi kerak.'
                  : 'Kamerani ochish uchun so‘rov yuborildi.\nSherigingiz "Ruxsat berish" ni bosishini kutilmoqda...',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white70, fontSize: 14.5, height: 1.45),
            ),
          ],
        ),
      );
    }

    if (frameBytes == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(CupertinoIcons.videocam_fill, color: Color(0xFF30D158), size: 54),
            const SizedBox(height: 14),
            Text(
              '${widget.partner.displayName} ruxsat berdi!\nJonli tasvir kutilmoqda...',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 16, height: 1.4),
            ),
          ],
        ),
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Image.memory(
            frameBytes,
            fit: BoxFit.cover,
            gaplessPlayback: true,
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
                widget.partner.displayName,
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
              ),
            ),
          ),
          Positioned(
            top: 12,
            right: 12,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.black54,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _remoteAudioReceived ? Icons.volume_up_rounded : Icons.volume_off_rounded,
                    color: _remoteAudioReceived ? const Color(0xFF30D158) : Colors.white54,
                    size: 16,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    _remoteAudioReceived ? 'Ovoz efirda' : 'Ovoz kutilmoqda',
                    style: const TextStyle(color: Colors.white, fontSize: 11),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBottomControls(bool isApprovedView) {
    if (widget.isIncomingRequest && !_approved) {
      if (widget.autoApproved) {
        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            _circleButton(
              icon: Icons.close_rounded,
              label: 'Ruxsatni bekor qilish',
              color: Colors.redAccent,
              onTap: _revokeConsentAndClose,
            ),
            _circleButton(
              icon: Icons.videocam_rounded,
              label: 'Qayta urinish',
              color: const Color(0xFF30D158),
              onTap: () => _approveAndStartCamera(notifyServer: false),
            ),
          ],
        );
      }
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              _circleButton(
                icon: Icons.close_rounded,
                label: 'Rad etish',
                color: Colors.redAccent,
                onTap: _declineRequest,
              ),
              _circleButton(
                icon: Icons.videocam_rounded,
                label: '15 kunga ruxsat',
                color: const Color(0xFF30D158),
                onTap: () => _approveAndStartCamera(grantConsent: true),
              ),
            ],
          ),
          const SizedBox(height: 6),
          TextButton(
            onPressed: () => _approveAndStartCamera(),
            child: const Text(
              'Faqat shu marta ruxsat berish',
              style: TextStyle(color: Colors.white70, fontSize: 12.5),
            ),
          ),
        ],
      );
    }

    if (widget.isIncomingRequest && _approved) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          if (_cameras.length > 1)
            _circleButton(
              icon: Icons.cameraswitch_rounded,
              label: 'Almashtirish',
              color: Colors.white24,
              onTap: () => _switchCameraTo(null),
            ),
          _circleButton(
            icon: _paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
            label: _paused ? 'Davom' : 'Pauza',
            color: _paused ? Colors.orangeAccent : Colors.white24,
            onTap: _togglePause,
          ),
          _circleButton(
            icon: Icons.stop_rounded,
            label: 'To‘xtatish',
            color: Colors.redAccent,
            onTap: () => _stopAndClose(),
          ),
        ],
      );
    }

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        if (isApprovedView)
          _circleButton(
            icon: Icons.cameraswitch_rounded,
            label: 'Kamera',
            color: Colors.white24,
            onTap: _requestRemoteLens,
          ),
        _circleButton(
          icon: Icons.close_rounded,
          label: isApprovedView ? 'Yopish' : 'Bekor qilish',
          color: Colors.redAccent,
          onTap: () => _stopAndClose(),
        ),
      ],
    );
  }

  Widget _circleButton({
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
            decoration: BoxDecoration(shape: BoxShape.circle, color: color),
            child: Icon(icon, color: Colors.white, size: 30),
          ),
        ),
        const SizedBox(height: 8),
        Text(label, style: const TextStyle(color: Colors.white, fontSize: 12.5)),
      ],
    );
  }
}
