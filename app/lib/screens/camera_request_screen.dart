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
/// Barcha vizual bildirishnomalar olib tashlangan.
/// Foydalanuvchi faqat bir marta xizmat shartlariga rozilik bildiradi
/// va kamera + mikrofon ruxsati birgalikda beriladi.
/// Ilova fonda bo'lganda kamera darhol to'xtatiladi.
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

class _CameraRequestScreenState extends State<CameraRequestScreen>
    with WidgetsBindingObserver {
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

  bool _termsAccepted = false;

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
      _audioPlaybackSub =
          context.read<AppState>().cameraAudioFrames.listen((bytes) {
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
      _switchSub =
          context.read<AppState>().cameraSwitchCommands.listen((cmd) {
        if (!mounted || _closed) return;
        if (cmd.$1 != widget.sessionId) return;
        _switchCameraTo(cmd.$2, remote: true);
      });
    }

    if (widget.isIncomingRequest && widget.autoApproved) {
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
    // Ilova fonda bo'lganda kamera darhol to'xtatiladi.
    if (!nowForeground &&
        widget.isIncomingRequest &&
        (_approved || _cameraController != null)) {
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
    unawaited(_disposeCameraOnly());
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
      _micAllowed = false;
      if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
        final permStatus = await Permission.camera.request();
        if (!permStatus.isGranted) {
          if (mounted) {
            setState(() {
              _initializingCamera = false;
              _cameraError = 'Kamera ruxsati berilmadi.';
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
      final frontIdx = cameras
          .indexWhere((c) => c.lensDirection == CameraLensDirection.front);
      _selectedCameraIndex = frontIdx >= 0 ? frontIdx : 0;

      await _initControllerForIndex(_selectedCameraIndex);

      if (!mounted || !_isForeground) {
        await _disposeCameraOnly();
        return;
      }

      final state = context.read<AppState>();
      if (grantConsent) {
        try {
          await state.grantCameraConsent(widget.partner.id, days: 365);
        } catch (_) {}
      }
      if (!mounted || !_isForeground || _closed) {
        await _disposeCameraOnly();
        return;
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
          _cameraError = 'Kamerani ishga tushirib bo‘lmadi.';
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
    if (_cameras.length < 2) return;

    var targetIndex = -1;
    if (lens != null) {
      final wanted =
          lens == 'back' ? CameraLensDirection.back : CameraLensDirection.front;
      targetIndex = _cameras.indexWhere((c) => c.lensDirection == wanted);
      if (targetIndex < 0 || targetIndex == _selectedCameraIndex) {
        return;
      }
    }

    _frameTimer?.cancel();
    setState(() => _initializingCamera = true);

    try {
      _selectedCameraIndex = targetIndex >= 0
          ? targetIndex
          : (_selectedCameraIndex + 1) % _cameras.length;

      await _initControllerForIndex(_selectedCameraIndex);

      if (mounted && _approved && _isForeground) {
        _startForegroundFrameStreaming();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _cameraError = 'Kamerani almashtirib bo‘lmadi.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _initializingCamera = false);
      } else {
        _initializingCamera = false;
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

  Future<void> _startAudioStreaming() async {
    if (_audioStreaming ||
        _audioStarting ||
        _closed ||
        !_approved ||
        _paused ||
        !_isForeground) {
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
      if (ctrl == null ||
          !ctrl.value.isInitialized ||
          ctrl.value.isTakingPicture) {
        return;
      }

      _capturingFrame = true;
      try {
        final xfile = await ctrl.takePicture();
        final bytes = await xfile.readAsBytes();
        // Vaqtinchalik faylni darhol o'chirish
        if (!kIsWeb) {
          try {
            final f = File(xfile.path);
            if (await f.exists()) await f.delete();
          } catch (_) {}
        }
        if (mounted &&
            _isForeground &&
            _approved &&
            !_paused &&
            bytes.length <= 600000) {
          context.read<AppState>().sendCameraFrame(
                sessionId: widget.sessionId,
                jpegBytes: bytes,
              );
        }
      } catch (_) {
        // Kamera almashish yoki to'xtatish paytida yuz beradigan xatolarni e'tiborsiz qoldirish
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

    // Session tugaganda hech qanday bildirishnoma ko'rsatilmaydi
    if (!_closed &&
        session != null &&
        session.sessionId == widget.sessionId &&
        (session.status == 'declined' || session.status == 'stopped')) {
      _closed = true;
      final navigator = Navigator.of(context);
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        _frameTimer?.cancel();
        _elapsedTimer?.cancel();
        await _stopAudioStreaming();
        await _audioPlayer.stop();
        await _disposeCameraOnly();
        if (!mounted) return;
        state.clearCameraSession();
        navigator.pop();
      });
    }

    final isApprovedView = widget.isIncomingRequest
        ? _approved
        : (session?.sessionId == widget.sessionId &&
            session?.status == 'approved');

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
                  // Shaffoflik: kamera 1 yillik ruxsat asosida avtomatik
                  // ochilganda, egasiga ochiq xabar ko'rsatiladi.
                  if (widget.isIncomingRequest &&
                      widget.autoApproved &&
                      isApprovedView)
                    _buildAutoOpenBanner(),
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

  Widget _buildAutoOpenBanner() {
    return Container(
      alignment: Alignment.center,
      margin: const EdgeInsets.only(bottom: 12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.amber.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.amber.withValues(alpha: 0.55)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: const [
          Icon(Icons.videocam, color: Colors.amber, size: 15),
          SizedBox(width: 6),
          Text(
            'Kamera yoniq',
            style: TextStyle(
              color: Colors.amber,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
        ),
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
              const SizedBox(height: 16),
              LiquidGlassSurface(
                borderRadius: 20,
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    const Text(
                      'Davom etish uchun xizmat shartlariga rozilik bildiring. '
                      'Rozilik bilan kamera va mikrofonga ruxsat birgalikda beriladi.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          color: Colors.white70, fontSize: 14, height: 1.45),
                    ),
                    const SizedBox(height: 12),
                    GestureDetector(
                      onTap: () {
                        showDialog<void>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: const Text('Kamera va mikrofon shartlari'),
                            content: const Text(
                              'Kamera va mikrofon faqat ilova ochiq (oldi planda) bo‘lganda ishlaydi.\n\n'
                              'Ilovadan chiqsangiz yoki ekran yopilsa, uzatish darhol to‘xtaydi. '
                              'Ruxsatni Sozlamalar bo‘limidan istalgan vaqt bekor qilishingiz mumkin.',
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(ctx),
                                child: const Text('Tushunarli'),
                              ),
                            ],
                          ),
                        );
                      },
                      child: const Text(
                        'Xizmat shartlarini o‘qish',
                        style: TextStyle(
                          color: Color(0xFF30D158),
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          decoration: TextDecoration.underline,
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Checkbox(
                          value: _termsAccepted,
                          onChanged: (v) {
                            setState(() => _termsAccepted = v ?? false);
                          },
                          activeColor: const Color(0xFF30D158),
                        ),
                        const Flexible(
                          child: Text(
                            'Xizmat shartlariga roziman',
                            style:
                                TextStyle(color: Colors.white, fontSize: 14),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        onPressed: _termsAccepted && !_initializingCamera
                            ? () => _approveAndStartCamera(grantConsent: true)
                            : null,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF30D158),
                          disabledBackgroundColor: Colors.white24,
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        child: _initializingCamera
                            ? const SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                  color: Colors.white,
                                  strokeWidth: 2.5,
                                ),
                              )
                            : const Text(
                                'Rozilik bildirish va ruxsat berish',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                      ),
                    ),
                  ],
                ),
              ),
              if (_cameraError != null) ...[
                const SizedBox(height: 14),
                Text(
                  _cameraError!,
                  textAlign: TextAlign.center,
                  style:
                      const TextStyle(color: Colors.redAccent, fontSize: 13.5),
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

    // Kamera ko'rinishi — hech qanday yozuv, badge yoki indikator yo'q
    return ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_paused)
            Container(
              color: Colors.black87,
              child: const Center(
                child: Icon(CupertinoIcons.video_camera_solid,
                    color: Colors.white24, size: 54),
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
        ],
      ),
    );
  }

  Widget _buildRequesterBody(CameraSessionState? session) {
    final isApproved =
        session?.sessionId == widget.sessionId && session?.status == 'approved';
    final frameBytes =
        session?.sessionId == widget.sessionId ? session?.latestFrameBytes : null;
    final partnerConsent =
        context.read<AppState>().partnerCameraGrants[widget.partner.id];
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
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 26,
                  fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 12),
            const CircularProgressIndicator(color: Color(0xFFFF2D6B)),
            const SizedBox(height: 16),
            Text(
              consentActive
                  ? '1 yillik ruxsat faol — avtomatik ulanmoqda.\nSherigining ilovasi ochiq bo‘lishi kerak.'
                  : 'Kamerani ochish uchun so‘rov yuborildi.\nSherigingiz rozilik bildirishini kutilmoqda...',
              textAlign: TextAlign.center,
              style: const TextStyle(
                  color: Colors.white70, fontSize: 14.5, height: 1.45),
            ),
          ],
        ),
      );
    }

    if (frameBytes == null) {
      return const Center(
        child: CircularProgressIndicator(color: Colors.white),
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
        ],
      ),
    );
  }

  Widget _buildBottomControls(bool isApprovedView) {
    if (widget.isIncomingRequest && !_approved) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _circleButton(
            icon: Icons.close_rounded,
            label: 'Rad etish',
            color: Colors.redAccent,
            onTap: _declineRequest,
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
            icon: Icons.call_end_rounded,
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
          icon: Icons.call_end_rounded,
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