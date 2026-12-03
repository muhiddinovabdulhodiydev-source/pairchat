import 'dart:math' as math;
import 'dart:typed_data';

enum DesignMode {
  auto,
  appleLiquidGlass,
  androidStandard,
}

class LocationPoint {
  final String userId;
  final double lat;
  final double lng;
  final double? accuracy;
  final double? speed;
  final double? heading;
  final int? battery;
  final bool isBackground;
  final bool devicePoweredOff;
  final DateTime updatedAt;

  const LocationPoint({
    required this.userId,
    required this.lat,
    required this.lng,
    this.accuracy,
    this.speed,
    this.heading,
    this.battery,
    this.isBackground = false,
    this.devicePoweredOff = false,
    required this.updatedAt,
  });

  factory LocationPoint.fromJson(Map<String, dynamic> json) {
    return LocationPoint(
      userId: (json['userId'] ?? '').toString(),
      lat: (json['lat'] as num?)?.toDouble() ?? 0.0,
      lng: (json['lng'] as num?)?.toDouble() ?? 0.0,
      accuracy: (json['accuracy'] as num?)?.toDouble(),
      speed: (json['speed'] as num?)?.toDouble(),
      heading: (json['heading'] as num?)?.toDouble(),
      battery: (json['battery'] as num?)?.toInt(),
      isBackground: json['isBackground'] == true,
      devicePoweredOff: json['devicePoweredOff'] == true,
      updatedAt: DateTime.tryParse((json['updatedAt'] ?? '').toString()) ?? DateTime.now(),
    );
  }

  /// Haversine distance in meters between two coordinates.
  double distanceMetersTo(LocationPoint other) {
    const earthRadius = 6371000.0;
    final dLat = _degToRad(other.lat - lat);
    final dLng = _degToRad(other.lng - lng);
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(_degToRad(lat)) *
            math.cos(_degToRad(other.lat)) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    final clampedA = a.clamp(0.0, 1.0);
    final c = 2 * math.atan2(math.sqrt(clampedA), math.sqrt(1 - clampedA));
    return earthRadius * c;
  }

  static double _degToRad(double deg) => deg * (math.pi / 180.0);

  static String formatDistance(double meters) {
    if (meters < 1000) {
      return '${meters.round()} m';
    }
    return '${(meters / 1000).toStringAsFixed(1)} km';
  }
}

class UserModel {
  final String id;
  final String username;
  final String displayName;
  final String role;
  final String avatarColor;
  final String? mood;
  final bool active;
  final bool online;
  final DateTime? lastSeenAt;
  final LocationPoint? location;

  const UserModel({
    required this.id,
    required this.username,
    required this.displayName,
    required this.role,
    required this.avatarColor,
    this.mood,
    required this.active,
    this.online = false,
    this.lastSeenAt,
    this.location,
  });

  bool get isSuperadmin => role == 'superadmin';

  String get initials {
    final parts = displayName.trim().split(RegExp(r'\s+'));
    if (parts.isEmpty || parts.first.isEmpty) return '?';
    if (parts.length == 1) return parts.first.substring(0, math.min(2, parts.first.length)).toUpperCase();
    return (parts[0][0] + parts[1][0]).toUpperCase();
  }

  factory UserModel.fromJson(Map<String, dynamic> json) {
    return UserModel(
      id: (json['id'] ?? '').toString(),
      username: (json['username'] ?? '').toString(),
      displayName: (json['displayName'] ?? json['username'] ?? '').toString(),
      role: (json['role'] ?? 'user').toString(),
      avatarColor: (json['avatarColor'] ?? '#0A84FF').toString(),
      mood: json['mood']?.toString(),
      active: json['active'] != false,
      online: json['online'] == true,
      lastSeenAt: json['lastSeenAt'] != null
          ? DateTime.tryParse(json['lastSeenAt'].toString())
          : null,
      location: json['location'] is Map<String, dynamic>
          ? LocationPoint.fromJson(json['location'] as Map<String, dynamic>)
          : null,
    );
  }

  UserModel copyWith({
    String? displayName,
    String? mood,
    bool clearMood = false,
    bool? active,
    bool? online,
    DateTime? lastSeenAt,
    LocationPoint? location,
  }) {
    return UserModel(
      id: id,
      username: username,
      displayName: displayName ?? this.displayName,
      role: role,
      avatarColor: avatarColor,
      mood: clearMood ? null : (mood ?? this.mood),
      active: active ?? this.active,
      online: online ?? this.online,
      lastSeenAt: lastSeenAt ?? this.lastSeenAt,
      location: location ?? this.location,
    );
  }
}

class ChatMessage {
  final String id;
  final String senderId;
  final String receiverId;
  final String type; // 'text' | 'location' | 'image' | 'audio' | 'heartbeat'
  final String effect; // 'love' (default Instagram Love effect) | 'none'
  final String text;
  final double? lat;
  final double? lng;
  final String? mediaId;
  final int? durationSec;
  final DateTime createdAt;
  final DateTime? readAt;

  const ChatMessage({
    required this.id,
    required this.senderId,
    required this.receiverId,
    this.type = 'text',
    this.effect = 'love',
    required this.text,
    this.lat,
    this.lng,
    this.mediaId,
    this.durationSec,
    required this.createdAt,
    this.readAt,
  });

  bool get isLocation => type == 'location' && lat != null && lng != null;
  bool get isImage => type == 'image' && mediaId != null;
  bool get isAudio => type == 'audio' && mediaId != null;
  bool get isHeartbeat => type == 'heartbeat';
  bool get hasLoveEffect => effect != 'none';

  Map<String, dynamic> toJson() => {
        'id': id,
        'senderId': senderId,
        'receiverId': receiverId,
        'type': type,
        'effect': effect,
        'text': text,
        'lat': lat,
        'lng': lng,
        'mediaId': mediaId,
        'durationSec': durationSec,
        'createdAt': createdAt.toIso8601String(),
        'readAt': readAt?.toIso8601String(),
      };

  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    return ChatMessage(
      id: (json['id'] ?? '').toString(),
      senderId: (json['senderId'] ?? '').toString(),
      receiverId: (json['receiverId'] ?? '').toString(),
      type: (json['type'] ?? 'text').toString(),
      effect: (json['effect'] ?? 'love').toString(),
      text: (json['text'] ?? '').toString(),
      lat: (json['lat'] as num?)?.toDouble(),
      lng: (json['lng'] as num?)?.toDouble(),
      mediaId: json['mediaId']?.toString(),
      durationSec: (json['durationSec'] as num?)?.toInt(),
      createdAt: DateTime.tryParse((json['createdAt'] ?? '').toString()) ?? DateTime.now(),
      readAt: json['readAt'] != null ? DateTime.tryParse(json['readAt'].toString()) : null,
    );
  }

  ChatMessage copyWith({DateTime? readAt}) {
    return ChatMessage(
      id: id,
      senderId: senderId,
      receiverId: receiverId,
      type: type,
      effect: effect,
      text: text,
      lat: lat,
      lng: lng,
      mediaId: mediaId,
      durationSec: durationSec,
      createdAt: createdAt,
      readAt: readAt ?? this.readAt,
    );
  }
}

class ChatSummary {
  final UserModel partner;
  final ChatMessage? lastMessage;
  final int unreadCount;

  const ChatSummary({
    required this.partner,
    this.lastMessage,
    this.unreadCount = 0,
  });

  factory ChatSummary.fromJson(Map<String, dynamic> json) {
    final partnerRaw = json['partner'];
    final partnerMap = partnerRaw is Map<String, dynamic>
        ? partnerRaw
        : (partnerRaw is Map ? Map<String, dynamic>.from(partnerRaw) : <String, dynamic>{});
    return ChatSummary(
      partner: UserModel.fromJson(partnerMap),
      lastMessage: json['lastMessage'] is Map<String, dynamic>
          ? ChatMessage.fromJson(json['lastMessage'] as Map<String, dynamic>)
          : null,
      unreadCount: (json['unreadCount'] as num?)?.toInt() ?? 0,
    );
  }

  ChatSummary copyWith({
    UserModel? partner,
    ChatMessage? lastMessage,
    int? unreadCount,
  }) {
    return ChatSummary(
      partner: partner ?? this.partner,
      lastMessage: lastMessage ?? this.lastMessage,
      unreadCount: unreadCount ?? this.unreadCount,
    );
  }
}

class PairModel {
  final String id;
  final String userAId;
  final String userBId;
  final String label;
  final UserModel? userA;
  final UserModel? userB;
  final DateTime createdAt;

  const PairModel({
    required this.id,
    required this.userAId,
    required this.userBId,
    required this.label,
    this.userA,
    this.userB,
    required this.createdAt,
  });

  factory PairModel.fromJson(Map<String, dynamic> json) {
    return PairModel(
      id: (json['id'] ?? '').toString(),
      userAId: (json['userAId'] ?? '').toString(),
      userBId: (json['userBId'] ?? '').toString(),
      label: (json['label'] ?? '').toString(),
      userA: json['userA'] is Map<String, dynamic>
          ? UserModel.fromJson(json['userA'] as Map<String, dynamic>)
          : null,
      userB: json['userB'] is Map<String, dynamic>
          ? UserModel.fromJson(json['userB'] as Map<String, dynamic>)
          : null,
      createdAt: DateTime.tryParse((json['createdAt'] ?? '').toString()) ?? DateTime.now(),
    );
  }
}

class PairInviteModel {
  final String id;
  final String fromUserId;
  final String toUserId;
  final String label;
  final String termsSummary;
  final String status;
  final UserModel? fromUser;

  const PairInviteModel({
    required this.id,
    required this.fromUserId,
    required this.toUserId,
    required this.label,
    required this.termsSummary,
    required this.status,
    this.fromUser,
  });

  factory PairInviteModel.fromJson(Map<String, dynamic> json) {
    return PairInviteModel(
      id: (json['id'] ?? '').toString(),
      fromUserId: (json['fromUserId'] ?? '').toString(),
      toUserId: (json['toUserId'] ?? '').toString(),
      label: (json['label'] ?? '').toString(),
      termsSummary: (json['termsSummary'] ??
              'Juftlik tasdiqlangach ikkala tomon chat, ochiq lokatsiya va tasdiqlanadigan video/audio qo‘ng‘iroqlardan foydalanishi mumkin.')
          .toString(),
      status: (json['status'] ?? 'pending').toString(),
      fromUser: json['fromUser'] is Map<String, dynamic>
          ? UserModel.fromJson(json['fromUser'] as Map<String, dynamic>)
          : null,
    );
  }
}

class ActiveCallState {
  final String callId;
  final String partnerId;
  final String partnerName;
  final bool isVideo;
  final bool isIncoming;
  final String status; // 'ringing' | 'connected' | 'declined' | 'ended'
  final Uint8List? latestPartnerFrameBytes;
  final DateTime? latestPartnerFrameAt;

  const ActiveCallState({
    required this.callId,
    required this.partnerId,
    required this.partnerName,
    required this.isVideo,
    required this.isIncoming,
    required this.status,
    this.latestPartnerFrameBytes,
    this.latestPartnerFrameAt,
  });

  ActiveCallState copyWith({
    String? status,
    Uint8List? latestPartnerFrameBytes,
    DateTime? latestPartnerFrameAt,
  }) =>
      ActiveCallState(
        callId: callId,
        partnerId: partnerId,
        partnerName: partnerName,
        isVideo: isVideo,
        isIncoming: isIncoming,
        status: status ?? this.status,
        latestPartnerFrameBytes: latestPartnerFrameBytes ?? this.latestPartnerFrameBytes,
        latestPartnerFrameAt: latestPartnerFrameAt ?? this.latestPartnerFrameAt,
      );
}

/// Time-limited camera consent granted by the camera owner.
/// `active == true` (status `allowed`) lets the partner auto-connect WITHOUT a
/// per-session prompt until `allowedUntil`. Every 1 year (365 days) the owner is re-asked.
class CameraConsentState {
  final String partnerId;
  final bool _active;
  final String status; // 'allowed' | 'expired'
  final DateTime? grantedAt;
  final DateTime? allowedUntil;
  final int windowDays;
  final DateTime? lastActivationAt;

  /// Dynamically checks expiration time so expired consents never stay active in memory.
  bool get active =>
      _active &&
      status == 'allowed' &&
      (allowedUntil == null || allowedUntil!.isAfter(DateTime.now()));

  const CameraConsentState({
    required this.partnerId,
    required bool active,
    required this.status,
    this.grantedAt,
    this.allowedUntil,
    this.windowDays = 365,
    this.lastActivationAt,
  }) : _active = active;

  factory CameraConsentState.fromJson(Map<String, dynamic> json, {required String partnerId}) {
    final active = json['active'] == true;
    return CameraConsentState(
      partnerId: partnerId,
      active: active,
      status: (json['status'] ?? (active ? 'allowed' : 'expired')).toString(),
      grantedAt: DateTime.tryParse((json['grantedAt'] ?? '').toString()),
      allowedUntil: DateTime.tryParse((json['allowedUntil'] ?? '').toString()),
      windowDays: (json['windowDays'] as num?)?.toInt() ?? 365,
      lastActivationAt: DateTime.tryParse((json['lastActivationAt'] ?? '').toString()),
    );
  }
}

/// Strictly foreground-only, consent-based live camera session.
/// Camera NEVER opens in background and NEVER activates before the target either
/// taps "Ruxsat berish" or previously granted a time-limited consent.
class CameraSessionState {
  final String sessionId;
  final String partnerId;
  final String partnerName;
  final bool isIncomingRequest; // true -> asked to share camera; false -> requester viewing feed
  final String status; // 'pending' | 'approved' | 'declined' | 'stopped'
  final String? stopReason;
  final Uint8List? latestFrameBytes;
  final DateTime? latestFrameAt;
  final bool autoApproved;
  final DateTime? consentUntil;

  const CameraSessionState({
    required this.sessionId,
    required this.partnerId,
    required this.partnerName,
    required this.isIncomingRequest,
    required this.status,
    this.stopReason,
    this.latestFrameBytes,
    this.latestFrameAt,
    this.autoApproved = false,
    this.consentUntil,
  });

  CameraSessionState copyWith({
    String? status,
    String? stopReason,
    Uint8List? latestFrameBytes,
    DateTime? latestFrameAt,
  }) =>
      CameraSessionState(
        sessionId: sessionId,
        partnerId: partnerId,
        partnerName: partnerName,
        isIncomingRequest: isIncomingRequest,
        status: status ?? this.status,
        stopReason: stopReason ?? this.stopReason,
        latestFrameBytes: latestFrameBytes ?? this.latestFrameBytes,
        latestFrameAt: latestFrameAt ?? this.latestFrameAt,
        autoApproved: autoApproved,
        consentUntil: consentUntil,
      );
}

String formatRelativeTimeUz(DateTime? dt) {
  if (dt == null) return 'noma‘lum';
  final diff = DateTime.now().difference(dt.toLocal());
  if (diff.inSeconds < 15) return 'hozirgina';
  if (diff.inSeconds < 60) return '${diff.inSeconds} soniya oldin';
  if (diff.inMinutes < 60) return '${diff.inMinutes} daqiqa oldin';
  if (diff.inHours < 24) return '${diff.inHours} soat oldin';
  return '${diff.inDays} kun oldin';
}
