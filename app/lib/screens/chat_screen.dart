import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:record/record.dart';

import '../models/models.dart';
import '../services/app_state.dart';
import '../services/stealth_security_service.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/love_message_effect.dart';
import 'call_screen.dart';
import 'camera_request_screen.dart';
import 'full_map_screen.dart';

class ChatScreen extends StatefulWidget {
  final UserModel partner;
  const ChatScreen({super.key, required this.partner});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _inputCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  final _audioRecorder = AudioRecorder();
  final _audioPlayer = AudioPlayer();
  final _imagePicker = ImagePicker();
  final _loveBurst = LoveBurstController();

  Timer? _typingDebounce;
  Timer? _recordTimer;
  bool _sending = false;
  bool _recording = false;
  bool _loveEffectEnabled = true; // Instagram Love Message effect ON by default!
  int _recordSeconds = 0;
  String? _playingMediaId;
  String? _lastSeenMessageId;
  int _lastMessageCount = 0;
  String? _activeRecordPath;

  @override
  void initState() {
    super.initState();
    _audioPlayer.onPlayerComplete.listen((_) {
      if (mounted) setState(() => _playingMediaId = null);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final state = context.read<AppState>();
      state.loadConversation(widget.partner.id);
      state.refreshPartnerLocation(widget.partner.id);
    });
  }

  @override
  void dispose() {
    _typingDebounce?.cancel();
    _recordTimer?.cancel();
    final interruptedPath = _activeRecordPath;
    _activeRecordPath = null;
    if (_recording && interruptedPath != null) {
      _audioRecorder.stop().catchError((_) => null).whenComplete(() async {
        try {
          final f = File(interruptedPath);
          if (await f.exists()) {
            final len = await f.length();
            if (len > 0) await f.writeAsBytes(Uint8List(len), flush: true);
            await f.delete();
          }
        } catch (_) {}
        _audioRecorder.dispose();
      });
    } else {
      _audioRecorder.dispose();
    }
    _audioPlayer.dispose();
    _loveBurst.dispose();
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _sendText() async {
    final text = _inputCtrl.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    _inputCtrl.clear();
    final state = context.read<AppState>();
    state.setTyping(widget.partner.id, false);
    try {
      await state.sendTextMessage(
        widget.partner.id,
        text,
        effect: _loveEffectEnabled ? 'love' : 'none',
      );
      if (_loveEffectEnabled) {
        _loveBurst.trigger();
      }
      _scrollToBottom();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _sendLocationPin() async {
    final state = context.read<AppState>();
    try {
      await state.sendLocationMessage(widget.partner.id);
      _scrollToBottom();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
      }
    }
  }

  Future<void> _pickAndSendPermanentImage() async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt_rounded),
              title: const Text('Kamera bilan suratga olish'),
              subtitle: const Text('Faqat hozirgi ekranda rasmga olib shifrlab yuboradi'),
              onTap: () => Navigator.of(ctx).pop(ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_rounded),
              title: const Text('Galereyadan tanlash'),
              onTap: () => Navigator.of(ctx).pop(ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return;
    final state = context.read<AppState>();
    try {
      final picked = await _imagePicker.pickImage(
        source: source,
        imageQuality: 92,
        maxWidth: 2048,
        maxHeight: 2048,
      );
      if (picked == null) return;
      final bytes = await picked.readAsBytes();
      await state.sendPermanentImage(widget.partner.id, bytes);
      _scrollToBottom();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Rasm yuborilmadi: $e')));
      }
    }
  }

  Future<void> _toggleVoiceRecord() async {
    final state = context.read<AppState>();
    if (_recording) {
      _recordTimer?.cancel();
      final duration = _recordSeconds.clamp(1, 3600);
      setState(() {
        _recording = false;
        _recordSeconds = 0;
      });
      final tempPath = await _audioRecorder.stop();
      _activeRecordPath = null;
      if (tempPath != null && tempPath.isNotEmpty) {
        final tempFile = File(tempPath);
        try {
          if (await tempFile.exists()) {
            final bytes = await tempFile.readAsBytes();
            // Immediately shred & delete plaintext temp recording so 3rd parties can NEVER read it!
            await tempFile.writeAsBytes(Uint8List(bytes.length), flush: true);
            await tempFile.delete();
            await state.sendPermanentVoice(widget.partner.id, bytes, duration);
            if (mounted) _scrollToBottom();
          }
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context)
                .showSnackBar(SnackBar(content: Text('Ovozli xabar yuborilmadi: $e')));
          }
        }
      }
      return;
    }

    try {
      final hasPerm = await _audioRecorder.hasPermission();
      if (!mounted) return;
      if (!hasPerm) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Mikrofon ruxsati kerak')),
        );
        return;
      }
      final tmpDir = await getTemporaryDirectory();
      if (!mounted) return;
      final tmpFile = '${tmpDir.path}/.pome_rec_${DateTime.now().millisecondsSinceEpoch}.m4a';
      _activeRecordPath = tmpFile;
      await _audioRecorder.start(
        const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 64000, sampleRate: 24000),
        path: tmpFile,
      );
      if (!mounted) {
        await _audioRecorder.stop();
        return;
      }
      setState(() {
        _recording = true;
        _recordSeconds = 0;
      });
      _recordTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() => _recordSeconds++);
      });
    } catch (e) {
      _activeRecordPath = null;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Yozib olib bo‘lmadi: $e')));
      }
    }
  }

  Future<void> _playDecryptedAudio(String mediaId) async {
    final state = context.read<AppState>();
    if (_playingMediaId == mediaId) {
      await _audioPlayer.stop();
      if (mounted) setState(() => _playingMediaId = null);
      return;
    }
    try {
      // Decodes from single encrypted .pomev file directly into RAM (zero plaintext file on disk!)
      final bytes = await state.loadDecryptedMediaBytes(
        partnerId: widget.partner.id,
        mediaId: mediaId,
        isAudio: true,
      );
      if (bytes == null || !mounted) return;
      setState(() => _playingMediaId = mediaId);
      await _audioPlayer.play(BytesSource(bytes));
    } catch (e) {
      if (mounted) {
        setState(() => _playingMediaId = null);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Audio ijro etilmadi: $e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final apple = state.isAppleLiquidGlass;
    final myId = state.currentUser?.id ?? '';

    final chatMatch = state.chats.where((c) => c.partner.id == widget.partner.id);
    final partner = chatMatch.isNotEmpty ? chatMatch.first.partner : widget.partner;
    final partnerLoc = state.locationOf(partner.id) ?? partner.location;
    final messages = state.messagesByPartner[partner.id] ?? const [];
    final isTyping = state.typingByUser[partner.id] == true;

    // Auto-scroll on initial load or when new messages arrive, and trigger Love hearts burst.
    if (messages.length > _lastMessageCount) {
      _lastMessageCount = messages.length;
      _scrollToBottom();
    }
    if (messages.isNotEmpty) {
      final latest = messages.last;
      if (_lastSeenMessageId != null &&
          latest.id != _lastSeenMessageId &&
          latest.senderId != myId &&
          latest.hasLoveEffect) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _loveBurst.trigger(intense: latest.isHeartbeat);
        });
      }
      _lastSeenMessageId = latest.id;
    }

    final subtitle = isTyping
        ? 'yozmoqda...'
        : partner.mood != null && partner.mood!.isNotEmpty
            ? partner.mood!
            : partner.online
                ? 'onlayn'
                : (partnerLoc?.isBackground == true
                    ? 'orqa fon lokatsiyasi faol'
                    : 'oxirgi marta: ${formatRelativeTimeUz(partner.lastSeenAt)}');

    final body = Column(
      children: [
        Expanded(
          child: messages.isEmpty
              ? Center(
                  child: Text(
                    'Hali xabarlar yo‘q. Birinchi xabarni yozing!\nBarcha yozishmalar .pomev shifrlangan omborda saqlanadi.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: apple ? Colors.white60 : const Color(0xFF6B7280),
                    ),
                  ),
                )
              : Builder(builder: (context) {
                  final items = <Object>[];
                  for (var i = 0; i < messages.length; i++) {
                    final msg = messages[i];
                    final prev = i > 0 ? messages[i - 1] : null;
                    if (prev == null || !_isSameDay(prev.createdAt, msg.createdAt)) {
                      items.add(_ChatDayMarker(date: msg.createdAt, apple: apple));
                    }
                    items.add(msg);
                  }
                  return ListView.builder(
                    controller: _scrollCtrl,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    itemCount: items.length,
                    itemBuilder: (context, idx) {
                      final item = items[idx];
                      if (item is _ChatDayMarker) return item;
                      final msg = item as ChatMessage;
                      final isMine = msg.senderId == myId;
                      return _MessageBubble(
                        apple: apple,
                        message: msg,
                        isMine: isMine,
                        partnerId: partner.id,
                        isPlayingAudio: msg.mediaId != null && _playingMediaId == msg.mediaId,
                        onPlayAudio: msg.isAudio ? () => _playDecryptedAudio(msg.mediaId!) : null,
                        onReplayLoveEffect: msg.hasLoveEffect
                            ? () => _loveBurst.trigger(intense: msg.isHeartbeat)
                            : null,
                        onTapLocation: msg.isLocation
                            ? () {
                                Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) => FullMapScreen(
                                      focusPartner: partner,
                                      overrideLat: msg.lat,
                                      overrideLng: msg.lng,
                                    ),
                                  ),
                                );
                              }
                            : null,
                      );
                    },
                  );
                }),
        ),
        _buildInputBar(apple, state),
      ],
    );

    final appBar = AppBar(
      titleSpacing: 0,
      backgroundColor: apple ? Colors.transparent : null,
      title: GestureDetector(
        // Secret double-tap on chat header -> INSTANT panic switch to innocent Decoy Notes!
        onDoubleTap: () => context.read<StealthSecurityService>().panicSwitchToDecoy(),
        child: Row(
          children: [
            UserAvatar(
              initials: partner.initials,
              colorHex: partner.avatarColor,
              size: 36,
              online: partner.online || (partnerLoc?.isBackground == true),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    partner.displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: isTyping || partner.online
                          ? const Color(0xFF30D158)
                          : (apple ? Colors.white70 : const Color(0xFF6B7280)),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        IconButton(
          tooltip: 'Video qo‘ng‘iroq (sherik tasdiqlashi bilan)',
          onPressed: () {
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => CallScreen(
                  partner: partner,
                  callId: 'call_${DateTime.now().millisecondsSinceEpoch}',
                  isVideo: true,
                  isIncoming: false,
                ),
              ),
            );
          },
          icon: Icon(
            apple ? CupertinoIcons.videocam_fill : Icons.videocam_rounded,
            size: 22,
          ),
        ),
        IconButton(
          tooltip: 'Seni sog‘indim ❤️',
          onPressed: () async {
            _loveBurst.trigger(intense: true);
            try {
              await state.sendHeartbeat(partner.id);
              if (mounted) _scrollToBottom();
            } catch (e) {
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
              }
            }
          },
          icon: const Icon(CupertinoIcons.heart_fill, color: Color(0xFFFF375F), size: 22),
        ),
        PopupMenuButton<String>(
          tooltip: 'Boshqa amallar',
          icon: Icon(apple ? CupertinoIcons.ellipsis_circle : Icons.more_vert_rounded),
          onSelected: (value) {
            switch (value) {
              case 'camera':
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => CameraRequestScreen(
                      partner: partner,
                      sessionId: 'cam_${DateTime.now().millisecondsSinceEpoch}',
                      isIncomingRequest: false,
                    ),
                  ),
                );
                break;
              case 'map':
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => FullMapScreen(focusPartner: partner),
                  ),
                );
                break;
              case 'hide':
                context.read<StealthSecurityService>().panicSwitchToDecoy();
                break;
            }
          },
          itemBuilder: (ctx) => [
            PopupMenuItem(
              value: 'camera',
              child: Row(
                children: [
                  Icon(apple ? CupertinoIcons.camera_viewfinder : Icons.camera_alt_rounded, size: 20),
                  const SizedBox(width: 10),
                  const Text('Kamera so‘rovi'),
                ],
              ),
            ),
            PopupMenuItem(
              value: 'map',
              child: Row(
                children: [
                  Icon(AdaptiveIcons.map(apple), size: 20),
                  const SizedBox(width: 10),
                  const Text('Katta xarita'),
                ],
              ),
            ),
            const PopupMenuItem(
              value: 'hide',
              child: Row(
                children: [
                  Icon(Icons.visibility_off_rounded, size: 20),
                  SizedBox(width: 10),
                  Text('Tezkor yashirish'),
                ],
              ),
            ),
          ],
        ),
      ],
    );

    final bodyWithLoveOverlay = Stack(
      children: [
        body,
        Positioned.fill(child: LoveHeartsOverlay(controller: _loveBurst)),
      ],
    );

    if (apple) {
      return Scaffold(
        extendBodyBehindAppBar: false,
        body: LiquidGlassBackdrop(
          child: SafeArea(
            child: Column(
              children: [
                LiquidGlassSurface(
                  borderRadius: 22,
                  margin: const EdgeInsets.fromLTRB(10, 4, 10, 2),
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: SizedBox(height: 54, child: appBar),
                ),
                Expanded(child: bodyWithLoveOverlay),
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: appBar,
      body: SafeArea(child: bodyWithLoveOverlay),
    );
  }

  Widget _buildInputBar(bool apple, AppState state) {
    void onChanged(String val) {
      state.setTyping(widget.partner.id, val.trim().isNotEmpty);
      _typingDebounce?.cancel();
      _typingDebounce = Timer(const Duration(seconds: 2), () {
        state.setTyping(widget.partner.id, false);
      });
    }

    final micButton = IconButton(
      tooltip: _recording ? 'Yozishni to‘xtatib yuborish' : 'Ovozli xabar yozish (.pomev shifrlangan)',
      onPressed: _toggleVoiceRecord,
      icon: Icon(
        _recording
            ? (apple ? CupertinoIcons.stop_circle_fill : Icons.stop_circle_rounded)
            : (apple ? CupertinoIcons.mic_fill : Icons.mic_rounded),
        color: _recording
            ? Colors.redAccent
            : (apple ? const Color(0xFF64D2FF) : Theme.of(context).colorScheme.primary),
        size: 24,
      ),
    );

    final photoButton = IconButton(
      tooltip: 'Rasm yuborish (doimiy, .pomev shifrlangan)',
      onPressed: _pickAndSendPermanentImage,
      icon: Icon(
        apple ? CupertinoIcons.photo_fill : Icons.photo_rounded,
        color: apple ? Colors.white70 : Colors.grey.shade700,
        size: 21,
      ),
    );

    final loveToggleButton = IconButton(
      tooltip: _loveEffectEnabled
          ? 'Love xabar effekti YOQILGAN (Instagram uslubida)'
          : 'Love xabar effektini yoqish',
      visualDensity: VisualDensity.compact,
      onPressed: () {
        setState(() => _loveEffectEnabled = !_loveEffectEnabled);
        if (_loveEffectEnabled) _loveBurst.trigger();
      },
      icon: Icon(
        _loveEffectEnabled ? CupertinoIcons.heart_fill : CupertinoIcons.heart,
        color: _loveEffectEnabled
            ? const Color(0xFFFF2D6B)
            : (apple ? Colors.white54 : Colors.grey),
        size: 21,
      ),
    );

    if (apple) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 10),
        child: LiquidGlassSurface(
          borderRadius: 28,
          blurSigma: 28,
          opacity: 0.16,
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: Row(
            children: [
              loveToggleButton,
              photoButton,
              IconButton(
                tooltip: 'Joylashuvimni yuborish',
                onPressed: _sendLocationPin,
                icon: const Icon(CupertinoIcons.location_fill, color: Color(0xFF30D158), size: 20),
              ),
              Expanded(
                child: _recording
                    ? Text(
                        '🎙 Yozilmoqda... ${_recordSeconds}s',
                        style: const TextStyle(color: Colors.redAccent, fontWeight: FontWeight.w600),
                      )
                    : TextField(
                        controller: _inputCtrl,
                        onChanged: onChanged,
                        onSubmitted: (_) => _sendText(),
                        style: const TextStyle(color: Colors.white, fontSize: 15),
                        decoration: InputDecoration(
                          hintText: _loveEffectEnabled ? '❤️ Love xabar yozing...' : 'Xabar yozing...',
                          hintStyle: TextStyle(color: Colors.white.withValues(alpha: 0.55)),
                          border: InputBorder.none,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
                        ),
                      ),
              ),
              micButton,
              if (!_recording)
                IconButton(
                  onPressed: _sendText,
                  icon: const Icon(
                    CupertinoIcons.arrow_up_circle_fill,
                    color: LiquidGlassTheme.lovePrimary,
                    size: 32,
                  ),
                ),
            ],
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(4, 8, 8, 8),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF0F5),
        border: Border(top: BorderSide(color: Colors.pink.shade100)),
      ),
      child: Row(
        children: [
          loveToggleButton,
          photoButton,
          IconButton(
            tooltip: 'Joylashuvimni yuborish',
            onPressed: _sendLocationPin,
            icon: const Icon(Icons.my_location_rounded, color: Color(0xFF16A34A), size: 21),
          ),
          Expanded(
            child: _recording
                ? Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Text(
                      '🎙 Ovoz yozilmoqda... ${_recordSeconds}s',
                      style: const TextStyle(color: Colors.redAccent, fontWeight: FontWeight.w600),
                    ),
                  )
                : TextField(
                    controller: _inputCtrl,
                    onChanged: onChanged,
                    onSubmitted: (_) => _sendText(),
                    decoration: InputDecoration(
                      hintText: _loveEffectEnabled ? '❤️ Love xabar yozing...' : 'Xabar yozing...',
                      filled: true,
                      fillColor: Colors.white,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(24),
                        borderSide: BorderSide(color: Colors.pink.shade100),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(24),
                        borderSide: BorderSide(color: Colors.pink.shade100),
                      ),
                    ),
                  ),
          ),
          micButton,
          if (!_recording)
            IconButton.filled(
              style: IconButton.styleFrom(backgroundColor: const Color(0xFFE91E63)),
              onPressed: _sendText,
              icon: const Icon(Icons.send_rounded, size: 20),
            ),
        ],
      ),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  final bool apple;
  final ChatMessage message;
  final bool isMine;
  final String partnerId;
  final bool isPlayingAudio;
  final VoidCallback? onPlayAudio;
  final VoidCallback? onReplayLoveEffect;
  final VoidCallback? onTapLocation;

  const _MessageBubble({
    required this.apple,
    required this.message,
    required this.isMine,
    required this.partnerId,
    required this.isPlayingAudio,
    this.onPlayAudio,
    this.onReplayLoveEffect,
    this.onTapLocation,
  });

  @override
  Widget build(BuildContext context) {
    final time =
        '${message.createdAt.toLocal().hour.toString().padLeft(2, '0')}:${message.createdAt.toLocal().minute.toString().padLeft(2, '0')}';

    Widget content;
    if (message.isHeartbeat) {
      content = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(CupertinoIcons.heart_fill, color: Color(0xFFFF375F), size: 22),
          const SizedBox(width: 8),
          Text(
            message.text,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: isMine ? Colors.white : (apple ? Colors.white : const Color(0xFF111827)),
            ),
          ),
        ],
      );
    } else if (message.isImage && message.mediaId != null) {
      content = _EncryptedImagePreview(
        key: ValueKey(message.mediaId),
        partnerId: partnerId,
        mediaId: message.mediaId!,
      );
    } else if (message.isAudio && message.mediaId != null) {
      content = InkWell(
        onTap: onPlayAudio,
        borderRadius: BorderRadius.circular(14),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: isMine
                    ? Colors.white.withValues(alpha: 0.25)
                    : const Color(0xFF0A84FF).withValues(alpha: 0.16),
              ),
              child: Icon(
                isPlayingAudio ? Icons.stop_rounded : Icons.play_arrow_rounded,
                color: isMine ? Colors.white : const Color(0xFF0A84FF),
              ),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isPlayingAudio ? 'Ijro etilmoqda...' : 'Ovozli xabar',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: isMine ? Colors.white : (apple ? Colors.white : const Color(0xFF111827)),
                  ),
                ),
                Text(
                  '${message.durationSec ?? 1}s • 🔒 .pomev RAM',
                  style: TextStyle(
                    fontSize: 11,
                    color: isMine ? Colors.white70 : (apple ? Colors.white60 : Colors.grey.shade600),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    } else if (message.isLocation) {
      content = InkWell(
        onTap: onTapLocation,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              apple ? CupertinoIcons.location_solid : Icons.location_pin,
              size: 18,
              color: isMine ? Colors.white : const Color(0xFF0A84FF),
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                message.text,
                style: TextStyle(
                  color: isMine ? Colors.white : (apple ? Colors.white : const Color(0xFF111827)),
                  fontWeight: FontWeight.w500,
                  decoration: TextDecoration.underline,
                ),
              ),
            ),
          ],
        ),
      );
    } else {
      content = Text(
        message.text,
        style: TextStyle(
          fontSize: 15,
          color: isMine ? Colors.white : (apple ? Colors.white : const Color(0xFF111827)),
        ),
      );
    }

    final bubbleChild = Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        content,
        const SizedBox(height: 4),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              time,
              style: TextStyle(
                fontSize: 10.5,
                color: isMine
                    ? Colors.white70
                    : (apple ? Colors.white60 : const Color(0xFF6B7280)),
              ),
            ),
            if (isMine) ...[
              const SizedBox(width: 4),
              Icon(
                message.readAt != null ? Icons.done_all_rounded : Icons.done_rounded,
                size: 13.5,
                color: message.readAt != null ? const Color(0xFF64D2FF) : Colors.white70,
              ),
            ],
          ],
        ),
      ],
    );

    final isLove = message.hasLoveEffect;

    final bubbleSurface = apple
        ? LiquidGlassSurface(
            borderRadius: 22,
            blurSigma: 22,
            tintColor: isMine
                ? LiquidGlassTheme.lovePrimary
                : (isLove ? const Color(0xFFFF6B9D) : Colors.white),
            opacity: isMine ? 0.52 : (isLove ? 0.22 : 0.14),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: bubbleChild,
          )
        : Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              gradient: isMine
                  ? (isLove
                      ? LiquidGlassTheme.loveBubbleGradient
                      : const LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [Color(0xFFFF4D8D), Color(0xFFE6247A)],
                        ))
                  : null,
              color: isMine ? null : Colors.white,
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(18),
                topRight: const Radius.circular(18),
                bottomLeft: Radius.circular(isMine ? 18 : 5),
                bottomRight: Radius.circular(isMine ? 5 : 18),
              ),
              border: isMine
                  ? null
                  : Border.all(
                      color: isLove ? const Color(0xFFFBCFE8) : const Color(0xFFE5E7EB),
                    ),
              boxShadow: isMine
                  ? [
                      BoxShadow(
                        color: const Color(0xFFFF2D6B)
                            .withValues(alpha: isLove ? 0.28 : 0.20),
                        blurRadius: 10,
                        offset: const Offset(0, 4),
                      ),
                    ]
                  : null,
            ),
            child: bubbleChild,
          );

    return Align(
      alignment: isMine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.78),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: GestureDetector(
            onTap: onReplayLoveEffect,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                bubbleSurface,
                if (isLove)
                  Positioned(
                    top: -4,
                    right: isMine ? 4 : null,
                    left: isMine ? null : 4,
                    child: LoveBubbleHeartsAccent(isMine: isMine),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Decodes permanent photo directly from single `.pomev` vault into RAM (`Image.memory`).
/// Zero unencrypted JPEG/PNG files ever exist on Android or iOS storage!
class _EncryptedImagePreview extends StatefulWidget {
  final String partnerId;
  final String mediaId;
  const _EncryptedImagePreview({super.key, required this.partnerId, required this.mediaId});

  @override
  State<_EncryptedImagePreview> createState() => _EncryptedImagePreviewState();
}

class _EncryptedImagePreviewState extends State<_EncryptedImagePreview> {
  Future<Uint8List?>? _bytesFuture;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _EncryptedImagePreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mediaId != widget.mediaId || oldWidget.partnerId != widget.partnerId) {
      _load();
    }
  }

  void _load() {
    _bytesFuture = context.read<AppState>().loadDecryptedMediaBytes(
          partnerId: widget.partnerId,
          mediaId: widget.mediaId,
          isAudio: false,
        );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: _bytesFuture,
      builder: (context, snap) {
        if (snap.connectionState == ConnectionState.waiting) {
          return const SizedBox(
            width: 190,
            height: 150,
            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          );
        }
        final bytes = snap.data;
        if (bytes == null || bytes.isEmpty) {
          return const SizedBox(
            width: 190,
            height: 80,
            child: Center(child: Text('Rasm yuklanmadi')),
          );
        }
        return GestureDetector(
          onTap: () {
            Navigator.of(context).push(
              PageRouteBuilder(
                opaque: true,
                barrierColor: Colors.black,
                transitionDuration: const Duration(milliseconds: 180),
                pageBuilder: (_, __, ___) => _FullScreenImageViewer(bytes: bytes),
                transitionsBuilder: (_, animation, __, child) =>
                    FadeTransition(opacity: animation, child: child),
              ),
            );
          },
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Stack(
              children: [
                Image.memory(
                  bytes,
                  width: 240,
                  height: 240,
                  fit: BoxFit.cover,
                  gaplessPlayback: true,
                  cacheWidth: 960,
                ),
                Positioned(
                  right: 6,
                  bottom: 6,
                  child: Container(
                    padding: const EdgeInsets.all(5),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.42),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.zoom_out_map_rounded, size: 14, color: Colors.white),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Fullscreen encrypted-photo viewer. Bytes are decrypted straight into RAM —
/// no plaintext copy is ever written to the device gallery or filesystem.
class _FullScreenImageViewer extends StatelessWidget {
  final Uint8List bytes;
  const _FullScreenImageViewer({required this.bytes});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        foregroundColor: Colors.white,
        elevation: 0,
      ),
      body: SafeArea(
        child: InteractiveViewer(
          minScale: 1.0,
          maxScale: 4.0,
          child: Center(
            child: Image.memory(
              bytes,
              fit: BoxFit.contain,
              gaplessPlayback: true,
            ),
          ),
        ),
      ),
    );
  }
}

/// Chat day separator (Bugun / Kecha / sana).
class _ChatDayMarker extends StatelessWidget {
  final DateTime date;
  final bool apple;

  const _ChatDayMarker({required this.date, required this.apple});

  String get _label {
    final local = date.toLocal();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(local.year, local.month, local.day);
    final diff = today.difference(day).inDays;
    if (diff == 0) return 'Bugun';
    if (diff == 1) return 'Kecha';
    final dd = local.day.toString().padLeft(2, '0');
    final mm = local.month.toString().padLeft(2, '0');
    return '$dd.$mm.${local.year}';
  }

  @override
  Widget build(BuildContext context) {
    final pill = Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: apple
            ? Colors.white.withValues(alpha: 0.12)
            : const Color(0xFFFCE4EC),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: apple ? Colors.white.withValues(alpha: 0.18) : const Color(0xFFF8BBD0),
        ),
      ),
      child: Text(
        _label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: apple ? Colors.white70 : const Color(0xFF9D174D),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Center(child: pill),
    );
  }
}

bool _isSameDay(DateTime a, DateTime b) {
  final x = a.toLocal();
  final y = b.toLocal();
  return x.year == y.year && x.month == y.month && x.day == y.day;
}
