'use strict';

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

const DATA_DIR = process.env.DATA_DIR || path.join(__dirname, 'data');
const DB_FILE = path.join(DATA_DIR, 'db.json');

const PASSWORD_ITERATIONS = 310000;
const LEGACY_PASSWORD_ITERATIONS = 100000;
const SESSION_TTL_MS = 30 * 24 * 60 * 60 * 1000;

function hashPassword(password, salt = crypto.randomBytes(16).toString('hex')) {
  const derived = crypto
    .pbkdf2Sync(String(password), salt, PASSWORD_ITERATIONS, 32, 'sha256')
    .toString('hex');
  return `pbkdf2$${PASSWORD_ITERATIONS}$${salt}$${derived}`;
}

function verifyPassword(password, stored) {
  if (!stored) return false;
  try {
    let iterations = LEGACY_PASSWORD_ITERATIONS;
    let salt = '';
    let originalHex = '';
    if (stored.startsWith('pbkdf2$')) {
      const parts = stored.split('$');
      if (parts.length !== 4) return false;
      iterations = Number(parts[1]) || LEGACY_PASSWORD_ITERATIONS;
      salt = parts[2];
      originalHex = parts[3];
    } else if (stored.includes(':')) {
      [salt, originalHex] = stored.split(':');
    } else {
      return false;
    }
    const derivedHex = crypto
      .pbkdf2Sync(String(password), salt, iterations, 32, 'sha256')
      .toString('hex');
    const a = Buffer.from(originalHex, 'hex');
    const b = Buffer.from(derivedHex, 'hex');
    if (a.length === 0 || a.length !== b.length) return false;
    return crypto.timingSafeEqual(a, b);
  } catch {
    return false;
  }
}

function needsPasswordRehash(stored) {
  return !stored || !stored.startsWith(`pbkdf2$${PASSWORD_ITERATIONS}$`);
}

/// Session tokens are NEVER stored in plaintext: only their SHA-256 digest is persisted.
function hashToken(token) {
  return crypto.createHash('sha256').update(String(token)).digest('hex');
}

function generateId(prefix = '') {
  return `${prefix}${crypto.randomBytes(8).toString('hex')}`;
}

function generateToken() {
  return crypto.randomBytes(32).toString('hex');
}

class Store {
  constructor(dbFile = DB_FILE) {
    this.dbFile = dbFile;
    this.data = {
      users: [],
      pairs: [],
      pairInvites: [], // { id, fromUserId, toUserId, label, termsShown: true, status: 'pending'|'accepted'|'declined', createdAt }
      messages: [],
      media: {},        // mediaId -> { id, senderId, receiverId, kind, mimeType, storageBackend, firebasePath, dataBase64, size, createdAt }
      vaultBackups: {}, // userId -> { storageBackend, firebasePath, dataBase64, size, updatedAt }
      locations: {},    // userId -> { lat, lng, accuracy, speed, heading, battery, isBackground, updatedAt }
      sessions: {},     // sha256(token) -> { userId, createdAt }  (never plaintext tokens)
      cameraConsents: {}, // `${ownerId}:${granteeId}` -> { grantedAt, allowedUntil, windowDays, lastActivationAt }
      securityVersion: 2,
    };
    this._load();
    this._ensureSuperadmin();
  }

  _load() {
    const dir = path.dirname(this.dbFile);
    if (!fs.existsSync(dir)) {
      fs.mkdirSync(dir, { recursive: true });
    }
    if (fs.existsSync(this.dbFile)) {
      try {
        const raw = fs.readFileSync(this.dbFile, 'utf8');
        const parsed = JSON.parse(raw);
        this.data = {
          users: Array.isArray(parsed.users) ? parsed.users : [],
          pairs: Array.isArray(parsed.pairs) ? parsed.pairs : [],
          pairInvites: Array.isArray(parsed.pairInvites) ? parsed.pairInvites : [],
          messages: Array.isArray(parsed.messages) ? parsed.messages : [],
          media: parsed.media && typeof parsed.media === 'object' ? parsed.media : {},
          vaultBackups: parsed.vaultBackups && typeof parsed.vaultBackups === 'object' ? parsed.vaultBackups : {},
          locations: parsed.locations && typeof parsed.locations === 'object' ? parsed.locations : {},
          sessions: parsed.sessions && typeof parsed.sessions === 'object' ? parsed.sessions : {},
          cameraConsents:
            parsed.cameraConsents && typeof parsed.cameraConsents === 'object'
              ? parsed.cameraConsents
              : {},
          securityVersion: Number(parsed.securityVersion) || 1,
        };
        // Security v2 upgrade: wipe sessions that were persisted as plaintext tokens.
        if (this.data.securityVersion !== 2) {
          this.data.sessions = {};
          this.data.securityVersion = 2;
          this.save();
        }
      } catch (err) {
        console.error('[Store] Failed to load DB, backing up corrupt file before reinitializing:', err.message);
        try {
          const backupPath = `${this.dbFile}.corrupt.${Date.now()}`;
          fs.copyFileSync(this.dbFile, backupPath);
          console.error(`[Store] Corrupt DB backed up to ${backupPath}`);
        } catch (backupErr) {
          console.error('[Store] Failed to back up corrupt DB:', backupErr.message);
        }
      }
    }
  }

  save() {
    const dir = path.dirname(this.dbFile);
    if (!fs.existsSync(dir)) {
      fs.mkdirSync(dir, { recursive: true });
    }
    this.data.securityVersion = 2;
    const tmp = `${this.dbFile}.tmp`;
    fs.writeFileSync(tmp, JSON.stringify(this.data, null, 2), 'utf8');
    fs.renameSync(tmp, this.dbFile);
  }

  _ensureSuperadmin() {
    const existing = this.data.users.find((u) => u.role === 'superadmin');
    if (!existing) {
      const username = (process.env.SUPERADMIN_USERNAME || 'superadmin').toLowerCase();
      const password = process.env.SUPERADMIN_PASSWORD || 'SuperAdmin@2026';
      const now = new Date().toISOString();
      this.data.users.push({
        id: 'usr_superadmin',
        username,
        displayName: 'Superadmin',
        role: 'superadmin',
        passwordHash: hashPassword(password),
        avatarColor: '#0A84FF',
        active: true,
        createdAt: now,
        lastSeenAt: now,
      });
      this.save();
    }
  }

  sanitizeUser(user) {
    if (!user) return null;
    const loc = this.data.locations[user.id] || null;
    return {
      id: user.id,
      username: user.username,
      displayName: user.displayName,
      role: user.role,
      avatarColor: user.avatarColor || '#0A84FF',
      mood: user.mood || null,
      active: user.active !== false,
      createdAt: user.createdAt,
      lastSeenAt: user.lastSeenAt,
      location: loc,
    };
  }

  findUserByUsername(username) {
    const normalized = String(username || '').trim().toLowerCase();
    return this.data.users.find((u) => u.username === normalized) || null;
  }

  findUserById(id) {
    return this.data.users.find((u) => u.id === id) || null;
  }

  createSession(userId) {
    const token = generateToken();
    this.data.sessions[hashToken(token)] = {
      userId,
      createdAt: new Date().toISOString(),
    };
    this.save();
    return token;
  }

  getUserByToken(token) {
    if (!token) return null;
    const key = hashToken(token);
    const session = this.data.sessions[key];
    if (!session) return null;
    const createdAt = Date.parse(session.createdAt || '');
    if (Number.isFinite(createdAt) && Date.now() - createdAt > SESSION_TTL_MS) {
      delete this.data.sessions[key];
      this.save();
      return null;
    }
    const user = this.findUserById(session.userId);
    if (!user || user.active === false) return null;
    return user;
  }

  revokeSession(token) {
    const key = hashToken(token);
    if (this.data.sessions[key]) {
      delete this.data.sessions[key];
      this.save();
    }
  }

  revokeAllSessionsForUser(userId) {
    let changed = false;
    for (const [token, sess] of Object.entries(this.data.sessions)) {
      if (sess.userId === userId) {
        delete this.data.sessions[token];
        changed = true;
      }
    }
    if (changed) this.save();
  }

  createUser({ username, displayName, password, avatarColor }) {
    const normalized = String(username || '').trim().toLowerCase();
    if (!normalized || normalized.length < 3 || !/^[a-z0-9_.-]+$/.test(normalized)) {
      throw new Error('Username kamida 3 ta harf/raqamdan iborat bo‘lishi kerak (a-z, 0-9, _, ., -)');
    }
    if (!password || String(password).length < 4) {
      throw new Error('Parol kamida 4 ta belgidan iborat bo‘lishi kerak');
    }
    if (this.findUserByUsername(normalized)) {
      throw new Error('Bu username band');
    }
    const palette = ['#0A84FF', '#30D158', '#FF9F0A', '#BF5AF2', '#FF375F', '#64D2FF', '#5E5CE6'];
    const now = new Date().toISOString();
    const user = {
      id: generateId('usr_'),
      username: normalized,
      displayName: String(displayName || normalized).trim(),
      role: 'user',
      passwordHash: hashPassword(String(password)),
      avatarColor: avatarColor || palette[this.data.users.length % palette.length],
      active: true,
      createdAt: now,
      lastSeenAt: null,
    };
    this.data.users.push(user);
    this.save();
    return user;
  }

  updateUser(userId, updates) {
    const user = this.findUserById(userId);
    if (!user) throw new Error('Foydalanuvchi topilmadi');
    if (updates.displayName !== undefined) {
      user.displayName = String(updates.displayName).trim() || user.displayName;
    }
    if (updates.avatarColor !== undefined) {
      user.avatarColor = String(updates.avatarColor);
    }
    if (updates.active !== undefined && user.role !== 'superadmin') {
      user.active = Boolean(updates.active);
      if (!user.active) this.revokeAllSessionsForUser(user.id);
    }
    if (updates.password !== undefined && String(updates.password).length >= 4) {
      user.passwordHash = hashPassword(String(updates.password));
    }
    this.save();
    return user;
  }

  deleteUser(userId) {
    const user = this.findUserById(userId);
    if (!user) throw new Error('Foydalanuvchi topilmadi');
    if (user.role === 'superadmin') {
      throw new Error('Superadmin akkauntini o‘chirib bo‘lmaydi');
    }
    this.data.users = this.data.users.filter((u) => u.id !== userId);
    this.data.pairs = this.data.pairs.filter((p) => p.userAId !== userId && p.userBId !== userId);
    this.data.pairInvites = this.data.pairInvites.filter(
      (inv) => inv.fromUserId !== userId && inv.toUserId !== userId
    );
    this.data.messages = this.data.messages.filter((m) => m.senderId !== userId && m.receiverId !== userId);
    for (const [key, consent] of Object.entries(this.data.cameraConsents)) {
      if (
        consent &&
        (consent.ownerId === userId ||
          consent.granteeId === userId ||
          key.startsWith(`${userId}:`) ||
          key.endsWith(`:${userId}`))
      ) {
        delete this.data.cameraConsents[key];
      }
    }
    for (const [mid, rec] of Object.entries(this.data.media)) {
      if (rec && (rec.senderId === userId || rec.receiverId === userId)) {
        delete this.data.media[mid];
      }
    }
    delete this.data.vaultBackups[userId];
    delete this.data.locations[userId];
    this.revokeAllSessionsForUser(userId);
    this.save();
  }

  createPair(userAId, userBId, label = '') {
    if (userAId === userBId) {
      throw new Error('Bir xil foydalanuvchini o‘ziga para qilib bo‘lmaydi');
    }
    const a = this.findUserById(userAId);
    const b = this.findUserById(userBId);
    if (!a || !b) {
      throw new Error('Foydalanuvchilar topilmadi');
    }
    const existing = this.data.pairs.find(
      (p) =>
        (p.userAId === userAId && p.userBId === userBId) ||
        (p.userAId === userBId && p.userBId === userAId)
    );
    if (existing) {
      return existing;
    }
    const pair = {
      id: generateId('pair_'),
      userAId,
      userBId,
      label: String(label || '').trim(),
      createdAt: new Date().toISOString(),
    };
    this.data.pairs.push(pair);
    this.save();
    return pair;
  }

  deletePair(pairId) {
    const pair = this.data.pairs.find((p) => p.id === pairId);
    if (!pair) {
      throw new Error('Para topilmadi');
    }
    this.data.pairs = this.data.pairs.filter((p) => p.id !== pairId);
    delete this.data.cameraConsents[this._cameraConsentKey(pair.userAId, pair.userBId)];
    delete this.data.cameraConsents[this._cameraConsentKey(pair.userBId, pair.userAId)];
    this.save();
    return pair;
  }

  createPairInvite(fromUserId, toUserId, label = '') {
    if (fromUserId === toUserId) {
      throw new Error('O‘zingizga taklif yubora olmaysiz');
    }
    const fromUser = this.findUserById(fromUserId);
    const toUser = this.findUserById(toUserId);
    if (!fromUser || !toUser) {
      throw new Error('Foydalanuvchi topilmadi');
    }
    const existing = this.data.pairInvites.find(
      (inv) =>
        inv.status === 'pending' &&
        ((inv.fromUserId === fromUserId && inv.toUserId === toUserId) ||
          (inv.fromUserId === toUserId && inv.toUserId === fromUserId))
    );
    if (existing) return existing;

    const invite = {
      id: generateId('inv_'),
      fromUserId,
      toUserId,
      label: String(label || '').trim(),
      termsSummary:
        'Juftlik tasdiqlangach ikkala tomon o‘zaro chat yozishishi, rozilik bilan jonli lokatsiya almashishi va har safar tasdiqlash orqali video/audio qo‘ng‘iroq qilishi mumkin. Istalgan vaqtda o‘chirib qo‘yish mumkin.',
      status: 'pending',
      createdAt: new Date().toISOString(),
    };
    this.data.pairInvites.push(invite);
    this.save();
    return invite;
  }

  getPendingInvitesForUser(userId) {
    return this.data.pairInvites.filter((inv) => inv.toUserId === userId && inv.status === 'pending');
  }

  respondToPairInvite(inviteId, responderId, accept) {
    const inv = this.data.pairInvites.find((i) => i.id === inviteId);
    if (!inv) throw new Error('Juftlik taklifi topilmadi');
    if (inv.toUserId !== responderId) {
      throw new Error('Faqat taklif qilingan foydalanuvchi javob bera oladi');
    }
    if (inv.status !== 'pending') {
      throw new Error('Bu taklifga allaqachon javob berilgan');
    }
    inv.status = accept ? 'accepted' : 'declined';
    inv.respondedAt = new Date().toISOString();
    let pair = null;
    if (accept) {
      pair = this.createPair(inv.fromUserId, inv.toUserId, inv.label);
    }
    this.save();
    return { invite: inv, pair };
  }

  getPairsForUser(userId) {
    return this.data.pairs.filter((p) => p.userAId === userId || p.userBId === userId);
  }

  arePaired(userAId, userBId) {
    if (userAId === userBId) return false;
    const a = this.findUserById(userAId);
    const b = this.findUserById(userBId);
    if (!a || !b) return false;
    // Superadmin can chat with anyone; normal users chat with their assigned partners
    if (a.role === 'superadmin' || b.role === 'superadmin') return true;
    return this.data.pairs.some(
      (p) =>
        (p.userAId === userAId && p.userBId === userBId) ||
        (p.userAId === userBId && p.userBId === userAId)
    );
  }

  _cameraConsentKey(ownerId, granteeId) {
    return `${ownerId}:${granteeId}`;
  }

  /// Returns the stored camera consent (or null). `active`/`status` are derived from TTL.
  getCameraConsent(ownerId, granteeId) {
    if (!ownerId || !granteeId || ownerId === granteeId) return null;
    const raw = this.data.cameraConsents[this._cameraConsentKey(ownerId, granteeId)];
    if (!raw || !raw.allowedUntil) return null;
    const untilMs = Date.parse(raw.allowedUntil);
    if (!Number.isFinite(untilMs)) return null;
    const active = untilMs > Date.now();
    return {
      ownerId,
      granteeId,
      grantedAt: raw.grantedAt || null,
      allowedUntil: raw.allowedUntil,
      windowDays: Math.min(365, Math.max(1, Number(raw.windowDays) || 365)),
      lastActivationAt: raw.lastActivationAt || null,
      active,
      status: active ? 'allowed' : 'expired',
    };
  }

  getActiveCameraConsent(ownerId, granteeId) {
    const consent = this.getCameraConsent(ownerId, granteeId);
    return consent && consent.active ? consent : null;
  }

  /// Owner explicitly grants the grantee a time-limited (default 365 days / 1 year) camera consent.
  grantCameraConsent(ownerId, granteeId, days = 365) {
    if (!ownerId || !granteeId || ownerId === granteeId) {
      throw new Error('Kamera ruxsati uchun noto‘g‘ri foydalanuvchi');
    }
    if (!this.arePaired(ownerId, granteeId)) {
      throw new Error('Kamera ruxsati faqat juftlik ichida beriladi');
    }
    const windowDays = Math.min(365, Math.max(1, Math.floor(Number(days) || 365)));
    const now = new Date();
    const allowedUntil = new Date(now.getTime() + windowDays * 24 * 60 * 60 * 1000);
    const key = this._cameraConsentKey(ownerId, granteeId);
    const previous = this.data.cameraConsents[key] || {};
    this.data.cameraConsents[key] = {
      grantedAt: now.toISOString(),
      allowedUntil: allowedUntil.toISOString(),
      windowDays,
      lastActivationAt: previous.lastActivationAt || null,
    };
    this.save();
    return this.getCameraConsent(ownerId, granteeId);
  }

  revokeCameraConsent(ownerId, granteeId) {
    const key = this._cameraConsentKey(ownerId, granteeId);
    if (!this.data.cameraConsents[key]) return false;
    delete this.data.cameraConsents[key];
    this.save();
    return true;
  }

  recordCameraActivation(ownerId, granteeId) {
    const key = this._cameraConsentKey(ownerId, granteeId);
    const raw = this.data.cameraConsents[key];
    if (!raw || !raw.allowedUntil) return null;
    if (Date.parse(raw.allowedUntil) <= Date.now()) return null;
    const now = new Date().toISOString();
    raw.lastActivationAt = now;
    this.save();
    return now;
  }

  getPartnersForUser(userId) {
    const user = this.findUserById(userId);
    if (!user) return [];
    if (user.role === 'superadmin') {
      return this.data.users.filter((u) => u.id !== userId);
    }
    const partnerIds = new Set();
    for (const p of this.getPairsForUser(userId)) {
      partnerIds.add(p.userAId === userId ? p.userBId : p.userAId);
    }
    // Superadmin may open a chat with anyone. Ordinary users must NOT keep an
    // ex-partner chat merely because old messages exist: only the superadmin
    // controls when a pair is opened or dissolved.
    for (const m of this.data.messages) {
      const otherId = m.senderId === userId ? m.receiverId : m.receiverId === userId ? m.senderId : null;
      if (!otherId) continue;
      const other = this.findUserById(otherId);
      if (other && other.role === 'superadmin') partnerIds.add(other.id);
    }
    return this.data.users.filter((u) => partnerIds.has(u.id) && u.active !== false);
  }

  addMessage({
    senderId,
    receiverId,
    text,
    type = 'text',
    effect = 'love',
    lat = null,
    lng = null,
    mediaId = null,
    durationSec = null,
  }) {
    const msg = {
      id: generateId('msg_'),
      senderId,
      receiverId,
      type, // 'text' | 'location' | 'image' | 'audio' | 'heartbeat'
      effect: effect === 'none' ? 'none' : 'love', // Instagram Love effect by default
      text: String(text || '').trim(),
      lat: typeof lat === 'number' ? lat : null,
      lng: typeof lng === 'number' ? lng : null,
      mediaId: mediaId || null,
      durationSec: typeof durationSec === 'number' ? durationSec : null,
      permanent: true, // Nothing is ever view-once / disappearing
      createdAt: new Date().toISOString(),
      readAt: null,
    };
    this.data.messages.push(msg);
    if (this.data.messages.length > 5000) {
      this.data.messages = this.data.messages.slice(-5000);
    }
    this.save();
    return msg;
  }

  addMedia({
    id = null,
    senderId,
    receiverId,
    kind,
    mimeType,
    dataBase64 = null,
    firebasePath = null,
    storageBackend = 'local',
    size = 0,
  }) {
    const mediaId = id || generateId('med_');
    const computedSize = size || (dataBase64 ? Buffer.byteLength(String(dataBase64), 'base64') : 0);
    const record = {
      id: mediaId,
      senderId,
      receiverId,
      kind: kind === 'audio' ? 'audio' : 'image',
      mimeType: String(mimeType || 'application/octet-stream'),
      storageBackend, // 'firebase_storage' | 'local'
      firebasePath: firebasePath || null,
      // When stored in Firebase Storage, do NOT duplicate raw bytes in local db.json!
      dataBase64: storageBackend === 'firebase_storage' ? null : String(dataBase64 || ''),
      size: computedSize,
      createdAt: new Date().toISOString(),
    };
    this.data.media[mediaId] = record;
    this.save();
    return record;
  }

  saveVaultBackupMeta(userId, meta) {
    this.data.vaultBackups[userId] = {
      ...meta,
      updatedAt: new Date().toISOString(),
    };
    this.save();
    return this.data.vaultBackups[userId];
  }

  getVaultBackupMeta(userId) {
    return this.data.vaultBackups[userId] || null;
  }

  getMedia(mediaId) {
    return this.data.media[mediaId] || null;
  }

  updateMood(userId, mood) {
    const user = this.findUserById(userId);
    if (!user) throw new Error('Foydalanuvchi topilmadi');
    user.mood = mood ? String(mood).trim() : null;
    this.save();
    return user;
  }

  getMessagesBetween(userAId, userBId, limit = 100) {
    const list = this.data.messages.filter(
      (m) =>
        (m.senderId === userAId && m.receiverId === userBId) ||
        (m.senderId === userBId && m.receiverId === userAId)
    );
    return list.slice(-limit);
  }

  markMessagesRead(readerId, partnerId) {
    const now = new Date().toISOString();
    let changed = false;
    const readIds = [];
    for (const m of this.data.messages) {
      if (m.senderId === partnerId && m.receiverId === readerId && !m.readAt) {
        m.readAt = now;
        readIds.push(m.id);
        changed = true;
      }
    }
    if (changed) this.save();
    return readIds;
  }

  updateLocation(userId, loc) {
    const now = new Date().toISOString();
    const record = {
      userId,
      lat: Number(loc.lat),
      lng: Number(loc.lng),
      accuracy: loc.accuracy != null ? Number(loc.accuracy) : null,
      speed: loc.speed != null ? Number(loc.speed) : null,
      heading: loc.heading != null ? Number(loc.heading) : null,
      battery: loc.battery != null ? Number(loc.battery) : null,
      isBackground: Boolean(loc.isBackground),
      updatedAt: now,
    };
    this.data.locations[userId] = record;
    const user = this.findUserById(userId);
    if (user) {
      user.lastSeenAt = now;
    }
    this.save();
    return record;
  }

  markDevicePowerOff(userId) {
    const now = new Date().toISOString();
    const existing = this.data.locations[userId];
    if (existing) {
      existing.isBackground = false;
      existing.devicePoweredOff = true;
      existing.poweredOffAt = now;
    }
    const user = this.findUserById(userId);
    if (user) {
      user.lastSeenAt = now;
    }
    this.save();
    return existing || null;
  }
}

module.exports = {
  Store,
  hashPassword,
  verifyPassword,
  needsPasswordRehash,
};
