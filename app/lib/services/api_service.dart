import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';
import '../models/models.dart';

class ApiException implements Exception {
  final String message;
  final int? statusCode;
  ApiException(this.message, [this.statusCode]);

  @override
  String toString() => message;
}

class ApiService {
  String baseUrl;
  String? token;

  WebSocketChannel? _wsChannel;
  StreamSubscription? _wsSub;
  Timer? _reconnectTimer;
  Timer? _pingTimer;
  bool _shouldReconnect = false;

  final _eventsController = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get events => _eventsController.stream;

  ApiService({required this.baseUrl, this.token});

  String get _cleanBaseUrl => baseUrl.endsWith('/') ? baseUrl.substring(0, baseUrl.length - 1) : baseUrl;

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        if (token != null && token!.isNotEmpty) 'Authorization': 'Bearer $token',
      };

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final uri = Uri.parse('$_cleanBaseUrl$path');
    late http.Response res;
    try {
      switch (method) {
        case 'GET':
          res = await http.get(uri, headers: _headers).timeout(const Duration(seconds: 12));
          break;
        case 'POST':
          res = await http
              .post(uri, headers: _headers, body: jsonEncode(body ?? {}))
              .timeout(const Duration(seconds: 12));
          break;
        case 'PATCH':
          res = await http
              .patch(uri, headers: _headers, body: jsonEncode(body ?? {}))
              .timeout(const Duration(seconds: 12));
          break;
        case 'DELETE':
          res = await http.delete(uri, headers: _headers).timeout(const Duration(seconds: 12));
          break;
        default:
          throw ApiException('Noto‘g‘ri HTTP metod: $method');
      }
    } catch (e) {
      throw ApiException('Serverga ulanib bo‘lmadi ($_cleanBaseUrl): $e');
    }

    Map<String, dynamic> data;
    if (res.body.trim().isEmpty && res.statusCode == 204) {
      data = <String, dynamic>{};
    } else {
      try {
        final decoded = jsonDecode(res.body);
        if (decoded is Map<String, dynamic>) {
          data = decoded;
        } else {
          throw const FormatException('Expected JSON object');
        }
      } catch (_) {
        if (res.statusCode < 400) {
          throw ApiException('Server noto‘g‘ri javob qaytardi (${res.statusCode})', res.statusCode);
        }
        data = {'error': 'Server noto‘g‘ri javob qaytardi (${res.statusCode})'};
      }
    }

    if (res.statusCode >= 400) {
      throw ApiException((data['error'] ?? 'Xatolik yuz berdi').toString(), res.statusCode);
    }
    return data;
  }

  Future<(String, UserModel)> login(String username, String password) async {
    final data = await _request('POST', '/api/auth/login', body: {
      'username': username.trim(),
      'password': password,
    });
    final tok = data['token'].toString();
    final user = UserModel.fromJson(data['user'] as Map<String, dynamic>);
    token = tok;
    return (tok, user);
  }

  Future<UserModel> fetchMe() async {
    final data = await _request('GET', '/api/me');
    return UserModel.fromJson(data['user'] as Map<String, dynamic>);
  }

  Future<void> logout() async {
    try {
      await _request('POST', '/api/auth/logout');
    } catch (_) {}
    disconnectWebSocket();
    token = null;
  }

  Future<void> changePassword(String currentPassword, String newPassword) async {
    await _request('POST', '/api/me/password', body: {
      'currentPassword': currentPassword,
      'newPassword': newPassword,
    });
  }

  Future<UserModel> updateMood(String? mood) async {
    final data = await _request('POST', '/api/me/mood', body: {'mood': mood});
    return UserModel.fromJson(data['user'] as Map<String, dynamic>);
  }

  // ==================== SUPERADMIN ====================

  Future<(List<UserModel>, List<PairModel>)> fetchAdminOverview() async {
    final data = await _request('GET', '/api/admin/overview');
    final users = (data['users'] as List<dynamic>)
        .map((e) => UserModel.fromJson(e as Map<String, dynamic>))
        .toList();
    final pairs = (data['pairs'] as List<dynamic>)
        .map((e) => PairModel.fromJson(e as Map<String, dynamic>))
        .toList();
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
    final data = await _request('POST', '/api/admin/users', body: {
      'username': username.trim(),
      'displayName': displayName.trim(),
      'password': password,
      if (avatarColor != null) 'avatarColor': avatarColor,
      if (partnerId != null && partnerId.isNotEmpty) 'partnerId': partnerId,
      if (pairLabel != null && pairLabel.isNotEmpty) 'pairLabel': pairLabel,
    });
    return UserModel.fromJson(data['user'] as Map<String, dynamic>);
  }

  Future<UserModel> updateUser(
    String userId, {
    String? displayName,
    String? password,
    bool? active,
  }) async {
    final data = await _request('PATCH', '/api/admin/users/$userId', body: {
      if (displayName != null) 'displayName': displayName,
      if (password != null && password.isNotEmpty) 'password': password,
      if (active != null) 'active': active,
    });
    return UserModel.fromJson(data['user'] as Map<String, dynamic>);
  }

  Future<void> deleteUser(String userId) async {
    await _request('DELETE', '/api/admin/users/$userId');
  }

  Future<PairModel> createPair(String userAId, String userBId, {String label = ''}) async {
    final data = await _request('POST', '/api/admin/pairs', body: {
      'userAId': userAId,
      'userBId': userBId,
      'label': label,
    });
    return PairModel.fromJson(data['pair'] as Map<String, dynamic>);
  }

  Future<void> deletePair(String pairId) async {
    await _request('DELETE', '/api/admin/pairs/$pairId');
  }

  // ==================== EXPLICIT PAIR CONSENT INVITES ====================

  Future<List<PairInviteModel>> fetchPairInvites() async {
    final data = await _request('GET', '/api/pairs/invites');
    return (data['invites'] as List<dynamic>)
        .map((e) => PairInviteModel.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<PairInviteModel> sendPairInvite(String targetUserId, {String label = ''}) async {
    final data = await _request('POST', '/api/pairs/invite', body: {
      'targetUserId': targetUserId,
      'label': label,
    });
    return PairInviteModel.fromJson(data['invite'] as Map<String, dynamic>);
  }

  Future<void> respondToPairInvite(String inviteId, {required bool accept}) async {
    await _request('POST', '/api/pairs/invites/$inviteId/respond', body: {'accept': accept});
  }

  // ==================== TIME-LIMITED CAMERA CONSENT ====================

  Future<List<(String, CameraConsentState?, CameraConsentState?)>> fetchCameraConsents() async {
    final data = await _request('GET', '/api/camera/consents');
    return (data['consents'] as List<dynamic>).map((e) {
      final map = e as Map<String, dynamic>;
      final partnerId = (map['partnerId'] ?? '').toString();
      final mineJson = map['mine'];
      final partnerJson = map['partner'];
      return (
        partnerId,
        mineJson is Map<String, dynamic>
            ? CameraConsentState.fromJson(mineJson, partnerId: partnerId)
            : null,
        partnerJson is Map<String, dynamic>
            ? CameraConsentState.fromJson(partnerJson, partnerId: partnerId)
            : null,
      );
    }).toList();
  }

  Future<CameraConsentState> grantCameraConsent(String partnerId, {int days = 365}) async {
    final data = await _request('POST', '/api/camera/consent', body: {
      'partnerId': partnerId,
      'days': days,
    });
    return CameraConsentState.fromJson(
      data['consent'] as Map<String, dynamic>,
      partnerId: partnerId,
    );
  }

  Future<void> revokeCameraConsent(String partnerId) async {
    await _request('POST', '/api/camera/consent/revoke', body: {'partnerId': partnerId});
  }

  // ==================== CHAT ====================

  Future<List<ChatSummary>> fetchChats() async {
    final data = await _request('GET', '/api/chats');
    return (data['chats'] as List<dynamic>)
        .map((e) => ChatSummary.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<(UserModel?, List<ChatMessage>)> fetchMessages(String partnerId) async {
    final data = await _request('GET', '/api/chats/$partnerId/messages');
    final partner = data['partner'] is Map<String, dynamic>
        ? UserModel.fromJson(data['partner'] as Map<String, dynamic>)
        : null;
    final messages = (data['messages'] as List<dynamic>)
        .map((e) => ChatMessage.fromJson(e as Map<String, dynamic>))
        .toList();
    return (partner, messages);
  }

  Future<ChatMessage> sendMessage(
    String partnerId, {
    required String text,
    String type = 'text',
    String effect = 'love',
    double? lat,
    double? lng,
    String? mediaId,
    int? durationSec,
  }) async {
    final data = await _request('POST', '/api/chats/$partnerId/messages', body: {
      'type': type,
      'effect': effect,
      'text': text,
      if (lat != null) 'lat': lat,
      if (lng != null) 'lng': lng,
      if (mediaId != null) 'mediaId': mediaId,
      if (durationSec != null) 'durationSec': durationSec,
    });
    return ChatMessage.fromJson(data['message'] as Map<String, dynamic>);
  }

  Future<ChatMessage> uploadPermanentMedia({
    required String partnerId,
    required String kind, // 'image' | 'audio'
    Uint8List? bytes,
    String? firebasePath,
    String? mediaId,
    int? size,
    String? mimeType,
    String? caption,
    int? durationSec,
  }) async {
    final data = await _request('POST', '/api/chats/$partnerId/media', body: {
      'kind': kind,
      'mimeType': mimeType ?? 'application/octet-stream',
      if (bytes != null) 'dataBase64': base64Encode(bytes),
      if (firebasePath != null) 'firebasePath': firebasePath,
      if (mediaId != null) 'mediaId': mediaId,
      if (size != null) 'size': size,
      if (caption != null) 'caption': caption,
      if (durationSec != null) 'durationSec': durationSec,
    });
    return ChatMessage.fromJson(data['message'] as Map<String, dynamic>);
  }

  Future<({Uint8List? bytes, String? firebasePath, String storageBackend})> fetchMediaRecord(
    String mediaId,
  ) async {
    final data = await _request('GET', '/api/media/$mediaId');
    final b64 = data['dataBase64']?.toString();
    return (
      bytes: (b64 != null && b64.isNotEmpty) ? base64Decode(b64) : null,
      firebasePath: data['firebasePath']?.toString(),
      storageBackend: (data['storageBackend'] ?? 'local').toString(),
    );
  }

  Future<Map<String, dynamic>> uploadVaultBackup(Uint8List vaultBytes) async {
    return _request('POST', '/api/vault/backup', body: {
      'dataBase64': base64Encode(vaultBytes),
    });
  }

  Future<Uint8List?> downloadVaultBackup() async {
    final data = await _request('GET', '/api/vault/backup');
    final b64 = data['dataBase64']?.toString();
    if (b64 == null || b64.isEmpty) return null;
    return base64Decode(b64);
  }

  Future<Map<String, dynamic>> fetchStorageStatus() async {
    return _request('GET', '/api/storage/status');
  }

  Future<void> markRead(String partnerId) async {
    await _request('POST', '/api/chats/$partnerId/read');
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
    final data = await _request('POST', '/api/location', body: {
      'lat': lat,
      'lng': lng,
      if (accuracy != null) 'accuracy': accuracy,
      if (speed != null) 'speed': speed,
      if (heading != null) 'heading': heading,
      if (battery != null) 'battery': battery,
      'isBackground': isBackground,
    });
    return LocationPoint.fromJson(data['location'] as Map<String, dynamic>);
  }

  Future<LocationPoint?> fetchPartnerLocation(String partnerId) async {
    final data = await _request('GET', '/api/location/$partnerId');
    if (data['location'] is Map<String, dynamic>) {
      return LocationPoint.fromJson(data['location'] as Map<String, dynamic>);
    }
    return null;
  }

  Future<void> notifyPowerOff() async {
    try {
      await _request('POST', '/api/location/power-off');
    } catch (_) {}
  }

  // ==================== WEBSOCKET ====================

  void connectWebSocket() {
    if (token == null || token!.isEmpty) return;
    _shouldReconnect = true;
    _openSocket();
  }

  void _openSocket() {
    _wsSub?.cancel();
    _wsChannel?.sink.close();
    _pingTimer?.cancel();

    final wsBase = _cleanBaseUrl.startsWith('https://')
        ? _cleanBaseUrl.replaceFirst('https://', 'wss://')
        : _cleanBaseUrl.replaceFirst('http://', 'ws://');

    try {
      final uri = Uri.parse('$wsBase/ws?token=$token');
      _wsChannel = WebSocketChannel.connect(uri);
      _wsSub = _wsChannel!.stream.listen(
        (raw) {
          try {
            final decoded = jsonDecode(raw.toString()) as Map<String, dynamic>;
            if (!_eventsController.isClosed) {
              _eventsController.add(decoded);
            }
          } catch (_) {}
        },
        onDone: _scheduleReconnect,
        onError: (_) => _scheduleReconnect(),
      );

      _pingTimer = Timer.periodic(const Duration(seconds: 25), (_) {
        sendWsEvent({'event': 'ping'});
      });
    } catch (_) {
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect() {
    _pingTimer?.cancel();
    if (!_shouldReconnect) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 4), () {
      if (_shouldReconnect) _openSocket();
    });
  }

  void sendWsEvent(Map<String, dynamic> payload) {
    try {
      _wsChannel?.sink.add(jsonEncode(payload));
    } catch (_) {}
  }

  void sendTyping(String partnerId, bool isTyping) {
    sendWsEvent({
      'event': 'typing',
      'partnerId': partnerId,
      'isTyping': isTyping,
    });
  }

  void disconnectWebSocket() {
    _shouldReconnect = false;
    _reconnectTimer?.cancel();
    _pingTimer?.cancel();
    _wsSub?.cancel();
    _wsChannel?.sink.close();
    _wsChannel = null;
  }

  void dispose() {
    disconnectWebSocket();
    _eventsController.close();
  }
}
