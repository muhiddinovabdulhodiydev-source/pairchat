'use strict';

const fs = require('fs');
const crypto = require('crypto');

/**
 * Zero-dependency Firebase Storage (Google Cloud Storage) Adapter for po.me.
 *
 * Configuration via environment variables:
 *   FIREBASE_STORAGE_BUCKET        e.g. "pome-chat.firebasestorage.app" or "pome-chat.appspot.com"
 *   FIREBASE_SERVICE_ACCOUNT_PATH  e.g. "/Users/imac/pair_chat/firebase/service-account.json"
 *   (or FIREBASE_SERVICE_ACCOUNT_JSON containing raw JSON string)
 *
 * Uploads ALL encrypted media blobs (.pomeb) and single-file vault backups (.pomev)
 * directly into Firebase Storage using official RS256 Service Account OAuth2 tokens.
 * No external npm dependencies required!
 */
class FirebaseStorageAdapter {
  constructor(options = {}) {
    this.bucket = options.bucket || process.env.FIREBASE_STORAGE_BUCKET || '';
    this.serviceAccount = null;
    this._accessToken = null;
    this._tokenExpiresAt = 0;

    const jsonInline = options.serviceAccountJson || process.env.FIREBASE_SERVICE_ACCOUNT_JSON || '';
    const jsonPath = options.serviceAccountPath || process.env.FIREBASE_SERVICE_ACCOUNT_PATH || '';

    if (jsonInline) {
      try {
        this.serviceAccount = typeof jsonInline === 'string' ? JSON.parse(jsonInline) : jsonInline;
      } catch (err) {
        console.error('[FirebaseStorage] Invalid FIREBASE_SERVICE_ACCOUNT_JSON:', err.message);
      }
    } else if (jsonPath && fs.existsSync(jsonPath)) {
      try {
        this.serviceAccount = JSON.parse(fs.readFileSync(jsonPath, 'utf8'));
      } catch (err) {
        console.error('[FirebaseStorage] Failed to read service account file:', err.message);
      }
    }

    if (!this.bucket && this.serviceAccount && this.serviceAccount.project_id) {
      this.bucket = `${this.serviceAccount.project_id}.firebasestorage.app`;
    }
  }

  get isConfigured() {
    return Boolean(
      this.bucket &&
      this.serviceAccount &&
      this.serviceAccount.client_email &&
      this.serviceAccount.private_key
    );
  }

  getStatus() {
    return {
      configured: this.isConfigured,
      bucket: this.bucket || null,
      projectId: this.serviceAccount ? this.serviceAccount.project_id : null,
      mode: this.isConfigured ? 'firebase_storage' : 'local_fallback',
    };
  }

  _base64Url(input) {
    return Buffer.from(input)
      .toString('base64')
      .replace(/=/g, '')
      .replace(/\+/g, '-')
      .replace(/\//g, '_');
  }

  async _getAccessToken() {
    const nowSec = Math.floor(Date.now() / 1000);
    if (this._accessToken && nowSec < this._tokenExpiresAt - 60) {
      return this._accessToken;
    }
    if (!this.isConfigured) {
      throw new Error('Firebase Storage sozlanmagan');
    }

    const header = this._base64Url(JSON.stringify({ alg: 'RS256', typ: 'JWT' }));
    const claims = this._base64Url(
      JSON.stringify({
        iss: this.serviceAccount.client_email,
        scope: 'https://www.googleapis.com/auth/devstorage.read_write',
        aud: 'https://oauth2.googleapis.com/token',
        iat: nowSec,
        exp: nowSec + 3600,
      })
    );
    const unsignedJwt = `${header}.${claims}`;
    const signer = crypto.createSign('RSA-SHA256');
    signer.update(unsignedJwt);
    const signature = signer
      .sign(this.serviceAccount.private_key, 'base64')
      .replace(/=/g, '')
      .replace(/\+/g, '-')
      .replace(/\//g, '_');

    const assertion = `${unsignedJwt}.${signature}`;
    const res = await fetch('https://oauth2.googleapis.com/token', {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body: `grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Ajwt-bearer&assertion=${assertion}`,
    });

    if (!res.ok) {
      const txt = await res.text();
      throw new Error(`Firebase OAuth xatoligi (${res.status}): ${txt}`);
    }

    const data = await res.json();
    this._accessToken = data.access_token;
    this._tokenExpiresAt = nowSec + Number(data.expires_in || 3600);
    return this._accessToken;
  }

  /**
   * Uploads opaque encrypted binary bytes (.pomeb / .pomev) into Firebase Storage.
   */
  async uploadBytes(objectPath, buffer, contentType = 'application/octet-stream') {
    const token = await this._getAccessToken();
    const encodedName = encodeURIComponent(objectPath);
    const url = `https://storage.googleapis.com/upload/storage/v1/b/${encodeURIComponent(this.bucket)}/o?uploadType=media&name=${encodedName}`;

    const res = await fetch(url, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${token}`,
        'Content-Type': contentType,
      },
      body: buffer,
    });

    if (!res.ok) {
      const txt = await res.text();
      throw new Error(`Firebase Storage yuklash xatoligi (${res.status}): ${txt}`);
    }

    const meta = await res.json();
    return {
      bucket: this.bucket,
      objectPath,
      size: Number(meta.size || buffer.length),
      generation: meta.generation || null,
      gsUri: `gs://${this.bucket}/${objectPath}`,
    };
  }

  /**
   * Downloads opaque encrypted binary bytes (.pomeb / .pomev) from Firebase Storage.
   */
  async downloadBytes(objectPath) {
    const token = await this._getAccessToken();
    const encodedName = encodeURIComponent(objectPath);
    const url = `https://storage.googleapis.com/storage/v1/b/${encodeURIComponent(this.bucket)}/o/${encodedName}?alt=media`;

    const res = await fetch(url, {
      method: 'GET',
      headers: {
        Authorization: `Bearer ${token}`,
      },
    });

    if (res.status === 404) return null;
    if (!res.ok) {
      const txt = await res.text();
      throw new Error(`Firebase Storage yuklab olish xatoligi (${res.status}): ${txt}`);
    }

    const arrBuf = await res.arrayBuffer();
    return Buffer.from(arrBuf);
  }
}

module.exports = { FirebaseStorageAdapter };
