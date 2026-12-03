'use strict';

const fs = require('fs');
const http = require('http');
const path = require('path');
const { URL } = require('url');
const { SimpleWebSocketServer } = require('./ws-lite');
const { Store, verifyPassword, needsPasswordRehash } = require('./store');
const { FirebaseStorageAdapter } = require('./firebase-storage');

const MIME_TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'application/javascript; charset=utf-8',
  '.mjs': 'application/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.svg': 'image/svg+xml',
  '.ico': 'image/x-icon',
  '.wasm': 'application/wasm',
  '.ttf': 'font/ttf',
  '.otf': 'font/otf',
  '.woff': 'font/woff',
  '.woff2': 'font/woff2',
};

function createApp(options = {}) {
  const store = new Store(options.dbFile);
  const firebaseStorage = options.firebaseStorage || new FirebaseStorageAdapter(options.firebase || {});
  const webDistDir = options.webDistDir || path.join(__dirname, '..', 'app', 'build', 'web');
  // userId -> Set<WebSocket>
  const socketsByUser = new Map();
  // sessionId -> { sessionId, requesterId, targetId, approved, createdAt }
  // Enforces strict server-side consent: NO camera frames can be relayed unless target explicitly approved!
  const activeCameraSessions = new Map();

  // Simple in-memory brute-force protection for the login endpoint.
  const LOGIN_WINDOW_MS = 15 * 60 * 1000;
  const LOGIN_MAX_FAILURES = 8;
  const loginFailures = new Map(); // key (ip or user:<name>) -> { count, firstAt }

  function pruneLoginFailures() {
    if (loginFailures.size < 200) return;
    const now = Date.now();
    for (const [k, entry] of loginFailures) {
      if (now - entry.firstAt > LOGIN_WINDOW_MS) {
        loginFailures.delete(k);
      }
    }
  }

  function clientIp(req) {
    if (process.env.TRUST_PROXY === 'true') {
      const forwarded = String(req.headers['x-forwarded-for'] || '').split(',')[0].trim();
      if (forwarded) return forwarded;
    }
    return (req.socket && req.socket.remoteAddress) || 'unknown';
  }

  function isLoginRateLimited(key) {
    const entry = loginFailures.get(key);
    if (!entry) return false;
    if (Date.now() - entry.firstAt > LOGIN_WINDOW_MS) {
      loginFailures.delete(key);
      return false;
    }
    return entry.count >= LOGIN_MAX_FAILURES;
  }

  function recordLoginFailure(key) {
    pruneLoginFailures();
    const now = Date.now();
    const entry = loginFailures.get(key);
    if (!entry || now - entry.firstAt > LOGIN_WINDOW_MS) {
      loginFailures.set(key, { count: 1, firstAt: now });
      return;
    }
    entry.count += 1;
  }

  function clearLoginFailures(key) {
    loginFailures.delete(key);
  }

  function disconnectUserSockets(userId, code = 4003, reason = 'Account disabled') {
    const set = socketsByUser.get(userId);
    if (set) {
      for (const ws of Array.from(set)) {
        try {
          ws.close(code, reason);
        } catch {
          // ignore
        }
      }
      socketsByUser.delete(userId);
    }
    cleanupCameraSessionsForUser(userId, reason);
  }

  function cleanupCameraSessionsForPair(userAId, userBId, reason = 'pair_dissolved') {
    for (const [sid, session] of activeCameraSessions.entries()) {
      const matches =
        (session.requesterId === userAId && session.targetId === userBId) ||
        (session.requesterId === userBId && session.targetId === userAId);
      if (matches) {
        activeCameraSessions.delete(sid);
        sendToUser(session.requesterId, {
          event: 'camera_stop',
          sessionId: sid,
          fromUserId: session.targetId,
          reason,
        });
        sendToUser(session.targetId, {
          event: 'camera_stop',
          sessionId: sid,
          fromUserId: session.requesterId,
          reason,
        });
      }
    }
  }

  function isValidCoordinates(lat, lng) {
    if (lat == null || lng == null || lat === '' || lng === '') return false;
    const latNum = Number(lat);
    const lngNum = Number(lng);
    return (
      Number.isFinite(latNum) &&
      Number.isFinite(lngNum) &&
      latNum >= -90 &&
      latNum <= 90 &&
      lngNum >= -180 &&
      lngNum <= 180
    );
  }

  function cleanupCameraSessionsForUser(userId, reason = 'disconnected') {
    for (const [sid, session] of activeCameraSessions.entries()) {
      if (session.requesterId === userId || session.targetId === userId) {
        const otherId = session.requesterId === userId ? session.targetId : session.requesterId;
        activeCameraSessions.delete(sid);
        sendToUser(otherId, {
          event: 'camera_stop',
          sessionId: sid,
          fromUserId: userId,
          reason,
        });
      }
    }
  }

  function isOnline(userId) {
    const set = socketsByUser.get(userId);
    return Boolean(set && set.size > 0);
  }

  function sendToUser(userId, payload) {
    const set = socketsByUser.get(userId);
    if (!set) return;
    const data = JSON.stringify(payload);
    for (const ws of set) {
      if (ws.readyState === 1) {
        ws.send(data);
      }
    }
  }

  function broadcastPresence(userId, online) {
    const partners = store.getPartnersForUser(userId);
    const superadmins = store.data.users.filter((u) => u.role === 'superadmin');
    const recipients = new Set([...partners.map((u) => u.id), ...superadmins.map((u) => u.id)]);
    recipients.delete(userId);
    const user = store.findUserById(userId);
    for (const targetId of recipients) {
      sendToUser(targetId, {
        event: 'presence',
        userId,
        online,
        lastSeenAt: user ? user.lastSeenAt : new Date().toISOString(),
      });
    }
  }

  function broadcastLocation(userId, location) {
    const partners = store.getPartnersForUser(userId);
    const superadmins = store.data.users.filter((u) => u.role === 'superadmin');
    const recipients = new Set([...partners.map((u) => u.id), ...superadmins.map((u) => u.id)]);
    recipients.delete(userId);
    for (const targetId of recipients) {
      sendToUser(targetId, {
        event: 'location_update',
        userId,
        location,
      });
    }
  }

  function formatUserWithPresence(user) {
    const clean = store.sanitizeUser(user);
    if (!clean) return null;
    clean.online = isOnline(user.id);
    return clean;
  }

  function readJsonBody(req, maxBytes = 16 * 1024 * 1024) {
    return new Promise((resolve, reject) => {
      const chunks = [];
      let totalBytes = 0;
      let tooLarge = false;
      req.on('data', (chunk) => {
        if (tooLarge) return;
        const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
        totalBytes += buf.length;
        if (totalBytes > maxBytes) {
          tooLarge = true;
          chunks.length = 0;
          const err = new Error(`Fayl hajmi ${Math.round(maxBytes / (1024 * 1024))} MB dan oshmasligi kerak`);
          err.statusCode = 413;
          reject(err);
          req.resume();
          return;
        }
        chunks.push(buf);
      });
      req.on('end', () => {
        if (tooLarge) return;
        if (totalBytes === 0) return resolve({});
        try {
          resolve(JSON.parse(Buffer.concat(chunks).toString('utf8')));
        } catch {
          reject(new Error('Invalid JSON body'));
        }
      });
      req.on('error', (err) => {
        if (!tooLarge) reject(err);
      });
    });
  }

  function sendJson(res, status, data) {
    const payload = JSON.stringify(data);
    res.writeHead(status, {
      'Content-Type': 'application/json; charset=utf-8',
      'Access-Control-Allow-Origin': '*',
      'Access-Control-Allow-Methods': 'GET, POST, PATCH, PUT, DELETE, OPTIONS',
      'Access-Control-Allow-Headers': 'Content-Type, Authorization',
    });
    res.end(payload);
  }

  function extractToken(req, urlObj) {
    const authHeader = req.headers['authorization'] || '';
    if (authHeader.startsWith('Bearer ')) {
      return authHeader.slice(7).trim();
    }
    return urlObj.searchParams.get('token') || '';
  }

  async function handleRequest(req, res) {
    if (req.method === 'OPTIONS') {
      res.writeHead(204, {
        'Access-Control-Allow-Origin': '*',
        'Access-Control-Allow-Methods': 'GET, POST, PATCH, PUT, DELETE, OPTIONS',
        'Access-Control-Allow-Headers': 'Content-Type, Authorization',
      });
      return res.end();
    }

    let urlObj;
    try {
      urlObj = new URL(req.url || '/', `http://${req.headers.host || 'localhost'}`);
    } catch {
      return sendJson(res, 400, { error: 'Noto‘g‘ri so‘rov URL yoki Host sarlavhasi' });
    }
    const pathname = urlObj.pathname;

    // Serve compiled Flutter Web Demo bundle for all non-/api routes
    if (req.method === 'GET' && !pathname.startsWith('/api/') && fs.existsSync(webDistDir)) {
      const rootDir = path.resolve(webDistDir);
      const safeRel = pathname === '/' ? 'index.html' : pathname.replace(/^\/+/, '');
      let targetFile = path.resolve(rootDir, safeRel);
      const insideRoot = targetFile === rootDir || targetFile.startsWith(rootDir + path.sep);
      if (!insideRoot || !fs.existsSync(targetFile) || fs.statSync(targetFile).isDirectory()) {
        targetFile = path.join(rootDir, 'index.html');
      }
      if (fs.existsSync(targetFile)) {
        const ext = path.extname(targetFile).toLowerCase();
        res.writeHead(200, {
          'Content-Type': MIME_TYPES[ext] || 'application/octet-stream',
          'Cache-Control': ext === '.html' ? 'no-cache' : 'public, max-age=300',
        });
        const stream = fs.createReadStream(targetFile);
        stream.on('error', () => {
          if (!res.headersSent) {
            res.writeHead(500);
          }
          res.end();
        });
        stream.pipe(res);
        return;
      }
    }

    try {
      // Health check (includes Firebase Storage connection status)
      if (req.method === 'GET' && pathname === '/api/health') {
        return sendJson(res, 200, {
          ok: true,
          service: 'po.me Backend',
          time: new Date().toISOString(),
          usersCount: store.data.users.length,
          pairsCount: store.data.pairs.length,
          storage: firebaseStorage.getStatus(),
        });
      }

      // Login (NO public register endpoint - Superadmin only!)
      if (req.method === 'POST' && pathname === '/api/auth/login') {
        const ip = clientIp(req);
        if (isLoginRateLimited(ip)) {
          return sendJson(res, 429, {
            error: 'Juda ko‘p noto‘g‘ri urinish. 15 daqiqadan so‘ng qayta urinib ko‘ring.',
          });
        }
        const body = await readJsonBody(req);
        const normUserKey = `user:${String(body.username || '').trim().toLowerCase()}`;
        if (normUserKey.length > 5 && isLoginRateLimited(normUserKey)) {
          return sendJson(res, 429, {
            error: 'Juda ko‘p noto‘g‘ri urinish. 15 daqiqadan so‘ng qayta urinib ko‘ring.',
          });
        }
        const user = store.findUserByUsername(body.username);
        if (!user || !verifyPassword(String(body.password || ''), user.passwordHash)) {
          recordLoginFailure(ip);
          if (normUserKey.length > 5) recordLoginFailure(normUserKey);
          return sendJson(res, 401, { error: 'Username yoki parol noto‘g‘ri' });
        }
        if (user.active === false) {
          return sendJson(res, 403, { error: 'Akkauntingiz Superadmin tomonidan bloklangan' });
        }
        clearLoginFailures(ip);
        if (normUserKey.length > 5) clearLoginFailures(normUserKey);
        // Transparently upgrade legacy/weaker password hashes to PBKDF2-SHA256 310k.
        if (needsPasswordRehash(user.passwordHash)) {
          try {
            store.updateUser(user.id, { password: String(body.password) });
          } catch (_) {}
        }
        user.lastSeenAt = new Date().toISOString();
        const token = store.createSession(user.id);
        return sendJson(res, 200, {
          token,
          user: formatUserWithPresence(user),
        });
      }

      // Authenticate all remaining endpoints
      const token = extractToken(req, urlObj);
      const currentUser = store.getUserByToken(token);
      if (!currentUser) {
        return sendJson(res, 401, { error: 'Avtorizatsiya talab qilinadi' });
      }

      if (req.method === 'POST' && pathname === '/api/auth/logout') {
        store.revokeSession(token);
        return sendJson(res, 200, { ok: true });
      }

      if (req.method === 'GET' && pathname === '/api/me') {
        return sendJson(res, 200, { user: formatUserWithPresence(currentUser) });
      }

      if (req.method === 'POST' && pathname === '/api/me/mood') {
        const body = await readJsonBody(req);
        const updated = store.updateMood(currentUser.id, body.mood || null);
        const partners = store.getPartnersForUser(currentUser.id);
        for (const p of partners) {
          sendToUser(p.id, {
            event: 'mood_update',
            userId: currentUser.id,
            mood: updated.mood,
          });
        }
        return sendJson(res, 200, { user: formatUserWithPresence(updated) });
      }

      if (req.method === 'POST' && pathname === '/api/me/password') {
        const body = await readJsonBody(req);
        if (!verifyPassword(String(body.currentPassword || ''), currentUser.passwordHash)) {
          return sendJson(res, 400, { error: 'Joriy parol noto‘g‘ri' });
        }
        if (!body.newPassword || String(body.newPassword).length < 4) {
          return sendJson(res, 400, { error: 'Yangi parol kamida 4 ta belgidan iborat bo‘lishi kerak' });
        }
        store.updateUser(currentUser.id, { password: body.newPassword });
        return sendJson(res, 200, { ok: true });
      }

      // ==================== SUPERADMIN ROUTES ====================
      if (pathname.startsWith('/api/admin/')) {
        if (currentUser.role !== 'superadmin') {
          return sendJson(res, 403, { error: 'Faqat Superadmin ruxsatiga ega' });
        }

        if (req.method === 'GET' && pathname === '/api/admin/overview') {
          const users = store.data.users.map(formatUserWithPresence);
          const pairs = store.data.pairs.map((p) => ({
            ...p,
            userA: formatUserWithPresence(store.findUserById(p.userAId)),
            userB: formatUserWithPresence(store.findUserById(p.userBId)),
          }));
          return sendJson(res, 200, { users, pairs });
        }

        if (req.method === 'POST' && pathname === '/api/admin/users') {
          const body = await readJsonBody(req);
          const user = store.createUser({
            username: body.username,
            displayName: body.displayName,
            password: body.password,
            avatarColor: body.avatarColor,
          });
          let pair = null;
          if (body.partnerId) {
            pair = store.createPair(user.id, body.partnerId, body.pairLabel || '');
          }
          return sendJson(res, 201, {
            user: formatUserWithPresence(user),
            pair,
          });
        }

        const userMatch = pathname.match(/^\/api\/admin\/users\/([^/]+)$/);
        if (userMatch) {
          const targetId = decodeURIComponent(userMatch[1]);
          if (req.method === 'PATCH') {
            const body = await readJsonBody(req);
            const updated = store.updateUser(targetId, body);
            if (updated.active === false) {
              disconnectUserSockets(targetId, 4003, 'account_disabled');
            }
            return sendJson(res, 200, { user: formatUserWithPresence(updated) });
          }
          if (req.method === 'DELETE') {
            store.deleteUser(targetId);
            disconnectUserSockets(targetId, 4003, 'account_deleted');
            return sendJson(res, 200, { ok: true });
          }
        }

        if (req.method === 'POST' && pathname === '/api/admin/pairs') {
          const body = await readJsonBody(req);
          const pair = store.createPair(body.userAId, body.userBId, body.label || '');
          return sendJson(res, 201, {
            pair: {
              ...pair,
              userA: formatUserWithPresence(store.findUserById(pair.userAId)),
              userB: formatUserWithPresence(store.findUserById(pair.userBId)),
            },
          });
        }

        const pairMatch = pathname.match(/^\/api\/admin\/pairs\/([^/]+)$/);
        if (pairMatch && req.method === 'DELETE') {
          const pairId = decodeURIComponent(pairMatch[1]);
          const deletedPair = store.deletePair(pairId);
          if (deletedPair) {
            cleanupCameraSessionsForPair(deletedPair.userAId, deletedPair.userBId, 'pair_dissolved');
          }
          return sendJson(res, 200, { ok: true });
        }
      }

      // ==================== EXPLICIT PAIR CONSENT INVITES ====================
      if (req.method === 'GET' && pathname === '/api/pairs/invites') {
        const invites = store.getPendingInvitesForUser(currentUser.id).map((inv) => ({
          ...inv,
          fromUser: formatUserWithPresence(store.findUserById(inv.fromUserId)),
        }));
        return sendJson(res, 200, { invites });
      }

      if (req.method === 'POST' && pathname === '/api/pairs/invite') {
        // Opening (creating) a couple chat is a superadmin-only right.
        // Partners can never create, block or dissolve a pair themselves.
        if (currentUser.role !== 'superadmin') {
          return sendJson(res, 403, { error: 'Juftlik ochish faqat Superadmin huquqida' });
        }
        const body = await readJsonBody(req);
        const invite = store.createPairInvite(currentUser.id, body.targetUserId, body.label || '');
        const enriched = {
          ...invite,
          fromUser: formatUserWithPresence(currentUser),
        };
        sendToUser(body.targetUserId, { event: 'pair_invite', invite: enriched });
        return sendJson(res, 201, { invite: enriched });
      }

      const inviteRespMatch = pathname.match(/^\/api\/pairs\/invites\/([^/]+)\/respond$/);
      if (inviteRespMatch && req.method === 'POST') {
        const inviteId = decodeURIComponent(inviteRespMatch[1]);
        const body = await readJsonBody(req);
        const accept = Boolean(body.accept);
        const result = store.respondToPairInvite(inviteId, currentUser.id, accept);
        sendToUser(result.invite.fromUserId, {
          event: 'pair_invite_response',
          invite: result.invite,
          accepted: accept,
        });
        return sendJson(res, 200, result);
      }

      // ==================== CHAT & PARTNER ROUTES ====================
      if (req.method === 'GET' && pathname === '/api/chats') {
        const partners = store.getPartnersForUser(currentUser.id);
        const chats = partners.map((partner) => {
          const msgs = store.getMessagesBetween(currentUser.id, partner.id, 100);
          const lastMessage = msgs.length > 0 ? msgs[msgs.length - 1] : null;
          const unreadCount = msgs.filter(
            (m) => m.senderId === partner.id && m.receiverId === currentUser.id && !m.readAt
          ).length;
          return {
            partner: formatUserWithPresence(partner),
            lastMessage,
            unreadCount,
          };
        });
        chats.sort((a, b) => {
          const ta = a.lastMessage ? Date.parse(a.lastMessage.createdAt) : 0;
          const tb = b.lastMessage ? Date.parse(b.lastMessage.createdAt) : 0;
          return tb - ta;
        });
        return sendJson(res, 200, { chats });
      }

      const msgMatch = pathname.match(/^\/api\/chats\/([^/]+)\/messages$/);
      if (msgMatch) {
        const partnerId = decodeURIComponent(msgMatch[1]);
        if (!store.arePaired(currentUser.id, partnerId)) {
          return sendJson(res, 403, { error: 'Bu foydalanuvchi bilan suhbatlashish ruxsati yo‘q' });
        }

        if (req.method === 'GET') {
          const partner = store.findUserById(partnerId);
          const messages = store.getMessagesBetween(currentUser.id, partnerId, 150);
          return sendJson(res, 200, {
            partner: formatUserWithPresence(partner),
            messages,
          });
        }

        if (req.method === 'POST') {
          const body = await readJsonBody(req);
          const allowedTypes = new Set(['text', 'location', 'image', 'audio', 'heartbeat']);
          const type = allowedTypes.has(body.type) ? body.type : 'text';
          if (type === 'text' && !String(body.text || '').trim()) {
            return sendJson(res, 400, { error: 'Xabar bo‘sh bo‘lishi mumkin emas' });
          }
          if (String(body.text || '').length > 8000) {
            return sendJson(res, 400, { error: 'Xabar matni juda uzun (maks. 8000 belgi)' });
          }
          const latNum = body.lat != null ? Number(body.lat) : null;
          const lngNum = body.lng != null ? Number(body.lng) : null;
          if (
            (latNum != null && (!Number.isFinite(latNum) || latNum < -90 || latNum > 90)) ||
            (lngNum != null && (!Number.isFinite(lngNum) || lngNum < -180 || lngNum > 180))
          ) {
            return sendJson(res, 400, { error: 'Koordinatalar noto‘g‘ri' });
          }
          const msg = store.addMessage({
            senderId: currentUser.id,
            receiverId: partnerId,
            type,
            effect: body.effect || 'love',
            text: body.text || (type === 'location' ? 'Joriy lokatsiyam' : type === 'heartbeat' ? '❤️ Seni sog‘indim!' : ''),
            lat: latNum,
            lng: lngNum,
            mediaId: body.mediaId || null,
            durationSec: body.durationSec != null ? Number(body.durationSec) : null,
          });
          sendToUser(partnerId, { event: 'message', message: msg });
          sendToUser(currentUser.id, { event: 'message', message: msg });
          return sendJson(res, 201, { message: msg });
        }
      }

      // Permanent Photo & Voice Audio upload -> stored in Firebase Storage (.pomeb opaque binary)
      const mediaUploadMatch = pathname.match(/^\/api\/chats\/([^/]+)\/media$/);
      if (mediaUploadMatch && req.method === 'POST') {
        const partnerId = decodeURIComponent(mediaUploadMatch[1]);
        if (!store.arePaired(currentUser.id, partnerId)) {
          return sendJson(res, 403, { error: 'Bu foydalanuvchiga media yuborish ruxsati yo‘q' });
        }
        const body = await readJsonBody(req, 18 * 1024 * 1024);
        const kind = body.kind === 'audio' ? 'audio' : 'image';
        const pairKey = [currentUser.id, partnerId].sort().join('_');

        let media;
        // Mode A: Flutter client already uploaded encrypted blob directly to Firebase Storage SDK
        if (body.firebasePath && !body.dataBase64) {
          const firebasePath = String(body.firebasePath);
          // SECURITY: client-provided object path MUST stay inside this pair's own namespace.
          if (
            !firebasePath.startsWith(`pome_media/${pairKey}/`) ||
            !firebasePath.endsWith('.pomeb') ||
            firebasePath.includes('..')
          ) {
            return sendJson(res, 400, { error: 'Media yo‘li noto‘g‘ri' });
          }
          if (body.mediaId && store.getMedia(String(body.mediaId))) {
            return sendJson(res, 409, { error: 'Bu mediaId allaqachon mavjud' });
          }
          media = store.addMedia({
            id: body.mediaId ? String(body.mediaId) : null,
            senderId: currentUser.id,
            receiverId: partnerId,
            kind,
            mimeType: body.mimeType || 'application/octet-stream',
            storageBackend: 'firebase_storage',
            firebasePath,
            size: Number(body.size || 0),
          });
        } else {
          if (!body.dataBase64) {
            return sendJson(res, 400, { error: 'Media ma‘lumoti topilmadi' });
          }
          const rawBuf = Buffer.from(String(body.dataBase64), 'base64');
          if (rawBuf.length === 0 || rawBuf.length > 12 * 1024 * 1024) {
            return sendJson(res, 400, { error: 'Media fayl hajmi noto‘g‘ri (maks. 12 MB)' });
          }
          if (firebaseStorage.isConfigured) {
            // Mode B: Upload opaque binary blob directly to Firebase Storage from backend
            const generatedId = `med_${Date.now()}_${Math.random().toString(16).slice(2, 10)}`;
            const objectPath = `pome_media/${pairKey}/${generatedId}.pomeb`;
            await firebaseStorage.uploadBytes(objectPath, rawBuf, 'application/octet-stream');
            media = store.addMedia({
              id: generatedId,
              senderId: currentUser.id,
              receiverId: partnerId,
              kind,
              mimeType: 'application/octet-stream',
              storageBackend: 'firebase_storage',
              firebasePath: objectPath,
              size: rawBuf.length,
            });
          } else {
            // Local fallback when Firebase credentials are not configured yet
            media = store.addMedia({
              senderId: currentUser.id,
              receiverId: partnerId,
              kind,
              mimeType: body.mimeType || 'application/octet-stream',
              storageBackend: 'local',
              dataBase64: body.dataBase64,
              size: rawBuf.length,
            });
          }
        }

        const msg = store.addMessage({
          senderId: currentUser.id,
          receiverId: partnerId,
          type: kind,
          text: body.caption || (kind === 'audio' ? '🎙 Ovozli xabar' : '🖼 Rasm'),
          mediaId: media.id,
          durationSec: body.durationSec != null ? Number(body.durationSec) : null,
        });
        sendToUser(partnerId, { event: 'message', message: msg });
        sendToUser(currentUser.id, { event: 'message', message: msg });
        return sendJson(res, 201, {
          message: msg,
          mediaId: media.id,
          storageBackend: media.storageBackend,
          firebasePath: media.firebasePath,
        });
      }

      const mediaDownloadMatch = pathname.match(/^\/api\/media\/([^/]+)$/);
      if (mediaDownloadMatch && req.method === 'GET') {
        const mediaId = decodeURIComponent(mediaDownloadMatch[1]);
        const media = store.getMedia(mediaId);
        if (!media) {
          return sendJson(res, 404, { error: 'Media topilmadi' });
        }
        if (
          currentUser.role !== 'superadmin' &&
          media.senderId !== currentUser.id &&
          media.receiverId !== currentUser.id
        ) {
          return sendJson(res, 403, { error: 'Ruxsat yo‘q' });
        }

        let dataBase64 = media.dataBase64 || null;
        if (media.storageBackend === 'firebase_storage' && media.firebasePath && firebaseStorage.isConfigured) {
          const buf = await firebaseStorage.downloadBytes(media.firebasePath);
          if (!buf) {
            return sendJson(res, 404, { error: 'Fayl Firebase Storage da topilmadi' });
          }
          dataBase64 = buf.toString('base64');
        }

        return sendJson(res, 200, {
          id: media.id,
          kind: media.kind,
          mimeType: media.mimeType,
          storageBackend: media.storageBackend,
          firebasePath: media.firebasePath,
          dataBase64,
          size: media.size,
          createdAt: media.createdAt,
        });
      }

      // Single-file encrypted `.pomev` vault backup & restore on Firebase Storage
      if (req.method === 'POST' && pathname === '/api/vault/backup') {
        const body = await readJsonBody(req, 70 * 1024 * 1024);
        if (!body.dataBase64) {
          return sendJson(res, 400, { error: 'Shifrlangan .pomev fayl ma‘lumoti kerak' });
        }
        const rawBuf = Buffer.from(String(body.dataBase64), 'base64');
        const objectPath = `pome_vaults/${currentUser.id}/pome_vault.pomev`;
        let meta;
        if (firebaseStorage.isConfigured) {
          await firebaseStorage.uploadBytes(objectPath, rawBuf, 'application/octet-stream');
          meta = store.saveVaultBackupMeta(currentUser.id, {
            storageBackend: 'firebase_storage',
            firebasePath: objectPath,
            size: rawBuf.length,
            dataBase64: null,
          });
        } else {
          meta = store.saveVaultBackupMeta(currentUser.id, {
            storageBackend: 'local',
            firebasePath: null,
            size: rawBuf.length,
            dataBase64: String(body.dataBase64),
          });
        }
        return sendJson(res, 200, {
          ok: true,
          storageBackend: meta.storageBackend,
          firebasePath: meta.firebasePath,
          size: meta.size,
          updatedAt: meta.updatedAt,
        });
      }

      if (req.method === 'GET' && pathname === '/api/vault/backup') {
        const meta = store.getVaultBackupMeta(currentUser.id);
        if (!meta) {
          return sendJson(res, 404, { error: 'Zaxira nusxa hali yaratilmagan' });
        }
        let dataBase64 = meta.dataBase64 || null;
        if (meta.storageBackend === 'firebase_storage' && meta.firebasePath && firebaseStorage.isConfigured) {
          const buf = await firebaseStorage.downloadBytes(meta.firebasePath);
          if (!buf) return sendJson(res, 404, { error: 'Firebase zaxira fayli topilmadi' });
          dataBase64 = buf.toString('base64');
        }
        return sendJson(res, 200, {
          storageBackend: meta.storageBackend,
          firebasePath: meta.firebasePath,
          size: meta.size,
          updatedAt: meta.updatedAt,
          dataBase64,
        });
      }

      if (req.method === 'GET' && pathname === '/api/storage/status') {
        return sendJson(res, 200, {
          storage: firebaseStorage.getStatus(),
          vaultBackup: store.getVaultBackupMeta(currentUser.id)
            ? {
                storageBackend: store.getVaultBackupMeta(currentUser.id).storageBackend,
                firebasePath: store.getVaultBackupMeta(currentUser.id).firebasePath,
                size: store.getVaultBackupMeta(currentUser.id).size,
                updatedAt: store.getVaultBackupMeta(currentUser.id).updatedAt,
              }
            : null,
        });
      }

      const readMatch = pathname.match(/^\/api\/chats\/([^/]+)\/read$/);
      if (readMatch && req.method === 'POST') {
        const partnerId = decodeURIComponent(readMatch[1]);
        const readIds = store.markMessagesRead(currentUser.id, partnerId);
        if (readIds.length > 0) {
          sendToUser(partnerId, {
            event: 'messages_read',
            readerId: currentUser.id,
            messageIds: readIds,
          });
        }
        return sendJson(res, 200, { readIds });
      }

      // ==================== LOCATION ROUTES ====================
      if (req.method === 'POST' && pathname === '/api/location') {
        const body = await readJsonBody(req);
        if (!isValidCoordinates(body.lat, body.lng)) {
          return sendJson(res, 400, { error: 'lat (-90..90) va lng (-180..180) koordinatalari kerak' });
        }
        const loc = store.updateLocation(currentUser.id, body);
        broadcastLocation(currentUser.id, loc);
        return sendJson(res, 200, { location: loc });
      }

      if (req.method === 'POST' && pathname === '/api/location/power-off') {
        const loc = store.markDevicePowerOff(currentUser.id);
        broadcastLocation(currentUser.id, loc);
        return sendJson(res, 200, { ok: true, location: loc });
      }

      const partnerLocMatch = pathname.match(/^\/api\/location\/([^/]+)$/);
      if (partnerLocMatch && req.method === 'GET') {
        const targetId = decodeURIComponent(partnerLocMatch[1]);
        if (targetId !== currentUser.id && !store.arePaired(currentUser.id, targetId)) {
          return sendJson(res, 403, { error: 'Lokatsiyani ko‘rish ruxsati yo‘q' });
        }
        const loc = store.data.locations[targetId] || null;
        return sendJson(res, 200, {
          userId: targetId,
          online: isOnline(targetId),
          location: loc,
        });
      }

      // ==================== TIME-LIMITED CAMERA CONSENT ====================

      if (req.method === 'GET' && pathname === '/api/camera/consents') {
        const partners = store.getPartnersForUser(currentUser.id);
        const consents = partners.map((partner) => ({
          partnerId: partner.id,
          mine: store.getCameraConsent(currentUser.id, partner.id),
          partner: store.getCameraConsent(partner.id, currentUser.id),
        }));
        return sendJson(res, 200, { consents });
      }

      if (req.method === 'POST' && pathname === '/api/camera/consent') {
        const body = await readJsonBody(req);
        const partnerId = String(body.partnerId || '');
        if (!partnerId || !store.arePaired(currentUser.id, partnerId)) {
          return sendJson(res, 403, { error: 'Kamera ruxsati uchun juftlik topilmadi' });
        }
        const consent = store.grantCameraConsent(currentUser.id, partnerId, body.days ?? 15);
        sendToUser(partnerId, {
          event: 'camera_consent_updated',
          ownerId: currentUser.id,
          granteeId: partnerId,
          consent,
        });
        return sendJson(res, 200, { ok: true, consent });
      }

      if (req.method === 'POST' && pathname === '/api/camera/consent/revoke') {
        const body = await readJsonBody(req);
        const partnerId = String(body.partnerId || '');
        if (!partnerId || !store.arePaired(currentUser.id, partnerId)) {
          return sendJson(res, 403, { error: 'Kamera ruxsati uchun juftlik topilmadi' });
        }
        store.revokeCameraConsent(currentUser.id, partnerId);
        // Any auto-approved sessions based on the revoked consent end immediately.
        for (const [sid, session] of activeCameraSessions) {
          if (
            session.auto === true &&
            session.targetId === currentUser.id &&
            session.requesterId === partnerId
          ) {
            activeCameraSessions.delete(sid);
            sendToUser(partnerId, {
              event: 'camera_stop',
              sessionId: sid,
              fromUserId: currentUser.id,
              reason: 'consent_revoked',
            });
          }
        }
        sendToUser(partnerId, {
          event: 'camera_consent_updated',
          ownerId: currentUser.id,
          granteeId: partnerId,
          consent: null,
        });
        return sendJson(res, 200, { ok: true });
      }

      return sendJson(res, 404, { error: 'Endpoint topilmadi' });
    } catch (err) {
      const status = Number.isInteger(err.statusCode) ? err.statusCode : 400;
      return sendJson(res, status, { error: err.message || 'Server xatoligi' });
    }
  }

  const server = http.createServer(handleRequest);
  const wss = new SimpleWebSocketServer({ server, path: '/ws' });

  wss.on('connection', (ws, req) => {
    ws.on('error', () => {
      // Prevent unhandled EventEmitter errors from crashing the server
    });
    let urlObj;
    try {
      urlObj = new URL(req.url || '/ws', `http://${req.headers.host || 'localhost'}`);
    } catch {
      ws.close(1008, 'Invalid request');
      return;
    }
    const token = urlObj.searchParams.get('token') || '';
    const user = store.getUserByToken(token);
    if (!user) {
      ws.close(4001, 'Unauthorized');
      return;
    }

    if (!socketsByUser.has(user.id)) {
      socketsByUser.set(user.id, new Set());
    }
    socketsByUser.get(user.id).add(ws);
    user.lastSeenAt = new Date().toISOString();
    broadcastPresence(user.id, true);

    ws.send(JSON.stringify({ event: 'connected', userId: user.id }));

    ws.on('message', (raw) => {
      try {
        const liveUser = store.findUserById(user.id);
        if (!liveUser || liveUser.active === false) {
          ws.close(4003, 'Account disabled');
          return;
        }
        const data = JSON.parse(raw.toString());
        if (data.event === 'ping') {
          ws.send(JSON.stringify({ event: 'pong', time: Date.now() }));
        } else if (data.event === 'call_invite' && data.partnerId) {
          // Transparent mutual video/audio call invite — callee MUST explicitly accept before camera/mic activates
          if (store.arePaired(user.id, data.partnerId)) {
            sendToUser(data.partnerId, {
              event: 'call_invite',
              callId: data.callId || `call_${Date.now()}`,
              fromUserId: user.id,
              fromName: user.displayName,
              video: Boolean(data.video),
            });
          }
        } else if (data.event === 'call_accept' && data.partnerId) {
          if (store.arePaired(user.id, data.partnerId)) {
            sendToUser(data.partnerId, {
              event: 'call_accept',
              callId: data.callId,
              fromUserId: user.id,
              video: Boolean(data.video),
            });
          }
        } else if (data.event === 'call_decline' && data.partnerId) {
          if (store.arePaired(user.id, data.partnerId)) {
            sendToUser(data.partnerId, {
              event: 'call_decline',
              callId: data.callId,
              fromUserId: user.id,
            });
          }
        } else if (data.event === 'call_end' && data.partnerId) {
          if (store.arePaired(user.id, data.partnerId)) {
            sendToUser(data.partnerId, {
              event: 'call_end',
              callId: data.callId,
              fromUserId: user.id,
            });
          }
        } else if (data.event === 'call_frame' && data.partnerId && data.callId) {
          // Low-latency foreground video frame relay for active 1-on-1 video calls.
          // Only paired users may exchange frames, and hard size cap prevents abuse.
          const frameBase64 = typeof data.frameBase64 === 'string' ? data.frameBase64 : '';
          if (
            frameBase64.length > 0 &&
            frameBase64.length <= 1200000 &&
            store.arePaired(user.id, data.partnerId)
          ) {
            sendToUser(data.partnerId, {
              event: 'call_frame',
              callId: String(data.callId),
              fromUserId: user.id,
              frameBase64,
            });
          }
        } else if (data.event === 'camera_request' && data.partnerId) {
          // Consent-based foreground camera request:
          // If the camera owner previously granted a time-limited consent
          // (e.g. 15 days), the session is auto-approved. Otherwise the target
          // MUST explicitly approve via 'camera_accept' before any frame flows.
          if (store.arePaired(user.id, data.partnerId)) {
            // A retry (or a client restart) must never be silently swallowed:
            // close any stale session for this pair before starting the new one.
            for (const [sid, s] of activeCameraSessions) {
              if (s.requesterId === user.id && s.targetId === data.partnerId) {
                activeCameraSessions.delete(sid);
                sendToUser(s.targetId, {
                  event: s.approved ? 'camera_stop' : 'camera_decline',
                  sessionId: sid,
                  fromUserId: user.id,
                  ...(s.approved ? { reason: 'session_replaced' } : {}),
                });
              }
            }
            let sessionId = String(data.sessionId || `cam_${Date.now()}`);
            const existingSession = activeCameraSessions.get(sessionId);
            if (
              existingSession &&
              (existingSession.requesterId !== user.id || existingSession.targetId !== data.partnerId)
            ) {
              sessionId = `cam_${Date.now()}_${Math.random().toString(16).slice(2, 8)}`;
            }
            const consent = store.getActiveCameraConsent(data.partnerId, user.id);
            if (consent) {
              store.recordCameraActivation(data.partnerId, user.id);
              const refreshedConsent = store.getCameraConsent(data.partnerId, user.id);
              activeCameraSessions.set(sessionId, {
                sessionId,
                requesterId: user.id,
                targetId: data.partnerId,
                approved: true,
                auto: true,
                createdAt: Date.now(),
              });
              const targetUser = store.findUserById(data.partnerId);
              sendToUser(data.partnerId, {
                event: 'camera_auto_connect',
                sessionId,
                fromUserId: user.id,
                fromName: user.displayName,
                targetId: data.partnerId,
                requesterId: user.id,
                auto: true,
                allowedUntil: consent.allowedUntil,
              });
              sendToUser(user.id, {
                event: 'camera_auto_connect',
                sessionId,
                fromUserId: data.partnerId,
                fromName: targetUser ? targetUser.displayName : 'Sherigingiz',
                targetId: data.partnerId,
                requesterId: user.id,
                auto: true,
                allowedUntil: consent.allowedUntil,
              });
              sendToUser(data.partnerId, {
                event: 'camera_consent_updated',
                ownerId: data.partnerId,
                granteeId: user.id,
                consent: refreshedConsent,
              });
            } else {
              activeCameraSessions.set(sessionId, {
                sessionId,
                requesterId: user.id,
                targetId: data.partnerId,
                approved: false,
                createdAt: Date.now(),
              });
              sendToUser(data.partnerId, {
                event: 'camera_request',
                sessionId,
                fromUserId: user.id,
                fromName: user.displayName,
              });
            }
          }
        } else if (data.event === 'camera_accept' && data.sessionId) {
          const session = activeCameraSessions.get(String(data.sessionId));
          if (
            session &&
            session.targetId === user.id &&
            store.arePaired(session.requesterId, session.targetId)
          ) {
            session.approved = true;
            sendToUser(session.requesterId, {
              event: 'camera_accept',
              sessionId: session.sessionId,
              fromUserId: user.id,
              fromName: user.displayName,
            });
          }
        } else if (data.event === 'camera_decline' && data.sessionId) {
          const sid = String(data.sessionId);
          const session = activeCameraSessions.get(sid);
          if (session && (session.targetId === user.id || session.requesterId === user.id)) {
            const otherId = session.targetId === user.id ? session.requesterId : session.targetId;
            activeCameraSessions.delete(sid);
            sendToUser(otherId, {
              event: 'camera_decline',
              sessionId: sid,
              fromUserId: user.id,
            });
          } else if (data.partnerId && store.arePaired(user.id, data.partnerId)) {
            sendToUser(data.partnerId, {
              event: 'camera_decline',
              sessionId: sid,
              fromUserId: user.id,
            });
          }
        } else if (data.event === 'camera_frame' && data.sessionId) {
          // Server-side guard: relay camera frame ONLY when target explicitly approved this session
          const session = activeCameraSessions.get(String(data.sessionId));
          if (
            session &&
            session.approved === true &&
            session.targetId === user.id &&
            store.arePaired(session.requesterId, session.targetId) &&
            typeof data.frameBase64 === 'string' &&
            data.frameBase64.length > 0 &&
            data.frameBase64.length <= 900000
          ) {
            sendToUser(session.requesterId, {
              event: 'camera_frame',
              sessionId: session.sessionId,
              fromUserId: user.id,
              frameBase64: data.frameBase64,
              ts: Date.now(),
            });
          }
        } else if (data.event === 'camera_audio' && data.sessionId) {
          // Live PCM16 microphone chunks from the consenting camera owner.
          // Only an approved session may stream audio to its requester.
          const session = activeCameraSessions.get(String(data.sessionId));
          const audioBase64 = typeof data.audioBase64 === 'string' ? data.audioBase64 : '';
          if (
            session &&
            session.approved === true &&
            session.targetId === user.id &&
            store.arePaired(session.requesterId, session.targetId) &&
            audioBase64.length > 0 &&
            audioBase64.length <= 64000
          ) {
            sendToUser(session.requesterId, {
              event: 'camera_audio',
              sessionId: session.sessionId,
              fromUserId: user.id,
              audioBase64,
              ts: Date.now(),
            });
          }
        } else if (data.event === 'camera_switch' && data.sessionId) {
          // Requester asks the consenting camera owner to flip front/back lens.
          const session = activeCameraSessions.get(String(data.sessionId));
          if (
            session &&
            session.approved === true &&
            session.requesterId === user.id &&
            store.arePaired(session.requesterId, session.targetId)
          ) {
            sendToUser(session.targetId, {
              event: 'camera_switch',
              sessionId: session.sessionId,
              lens: data.lens === 'back' ? 'back' : 'front',
              fromUserId: user.id,
            });
          }
        } else if (data.event === 'camera_stop' && data.sessionId) {
          const sid = String(data.sessionId);
          const session = activeCameraSessions.get(sid);
          if (session && (session.targetId === user.id || session.requesterId === user.id)) {
            const otherId = session.targetId === user.id ? session.requesterId : session.targetId;
            activeCameraSessions.delete(sid);
            sendToUser(otherId, {
              event: 'camera_stop',
              sessionId: sid,
              fromUserId: user.id,
              reason: String(data.reason || 'user_stopped'),
            });
          } else if (data.partnerId && store.arePaired(user.id, data.partnerId)) {
            sendToUser(data.partnerId, {
              event: 'camera_stop',
              sessionId: sid,
              fromUserId: user.id,
              reason: String(data.reason || 'user_stopped'),
            });
          }
        } else if (data.event === 'typing' && data.partnerId) {
          if (store.arePaired(user.id, data.partnerId)) {
            sendToUser(data.partnerId, {
              event: 'typing',
              userId: user.id,
              isTyping: Boolean(data.isTyping),
            });
          }
        } else if (data.event === 'location_update' && isValidCoordinates(data.lat, data.lng)) {
          const loc = store.updateLocation(user.id, data);
          broadcastLocation(user.id, loc);
        } else if (data.event === 'send_message' && data.partnerId) {
          if (store.arePaired(user.id, data.partnerId)) {
            const msgType = data.type === 'location' ? 'location' : 'text';
            const text = String(data.text || '').trim();
            if (msgType === 'text' && (!text || text.length > 8000)) {
              return;
            }
            if (msgType === 'location' && !isValidCoordinates(data.lat, data.lng)) {
              return;
            }
            const msg = store.addMessage({
              senderId: user.id,
              receiverId: data.partnerId,
              type: msgType,
              text: text || (msgType === 'location' ? '📍 Jonli lokatsiya' : ''),
              lat: msgType === 'location' ? Number(data.lat) : null,
              lng: msgType === 'location' ? Number(data.lng) : null,
            });
            sendToUser(data.partnerId, { event: 'message', message: msg });
            sendToUser(user.id, { event: 'message', message: msg });
          }
        }
      } catch {
        // Ignore malformed messages
      }
    });

    ws.on('close', () => {
      const set = socketsByUser.get(user.id);
      if (set) {
        set.delete(ws);
        if (set.size === 0) {
          socketsByUser.delete(user.id);
          user.lastSeenAt = new Date().toISOString();
          broadcastPresence(user.id, false);
          cleanupCameraSessionsForUser(user.id, 'disconnected');
        }
      }
    });
  });

  return { server, wss, store };
}

if (require.main === module) {
  const PORT = Number(process.env.PORT || 8080);
  const HOST = process.env.HOST || '0.0.0.0';
  const { server } = createApp();
  server.listen(PORT, HOST, () => {
    console.log(`PairChat Backend ishga tushdi: http://${HOST}:${PORT}`);
    console.log(`Superadmin username: ${process.env.SUPERADMIN_USERNAME || 'superadmin'}`);
  });
}

module.exports = { createApp };
