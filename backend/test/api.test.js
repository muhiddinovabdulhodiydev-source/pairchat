'use strict';

const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { createApp } = require('../server');

async function req(baseUrl, method, route, body = null, token = null) {
  const headers = { 'Content-Type': 'application/json' };
  if (token) headers['Authorization'] = `Bearer ${token}`;
  const res = await fetch(`${baseUrl}${route}`, {
    method,
    headers,
    body: body ? JSON.stringify(body) : undefined,
  });
  const json = await res.json();
  return { status: res.status, json };
}

async function runTests() {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'pairchat-test-'));
  const dbFile = path.join(tmpDir, 'db.json');

  // Mock Firebase Storage adapter to verify ALL media & .pomev vault backups store in Firebase Storage!
  const mockCloudBucket = new Map();
  const mockFirebaseStorage = {
    isConfigured: true,
    getStatus: () => ({
      configured: true,
      bucket: 'pome-chat.firebasestorage.app',
      projectId: 'pome-chat',
      mode: 'firebase_storage',
    }),
    uploadBytes: async (objectPath, buffer) => {
      mockCloudBucket.set(objectPath, Buffer.from(buffer));
      return {
        bucket: 'pome-chat.firebasestorage.app',
        objectPath,
        size: buffer.length,
        gsUri: `gs://pome-chat.firebasestorage.app/${objectPath}`,
      };
    },
    downloadBytes: async (objectPath) => mockCloudBucket.get(objectPath) || null,
  };

  const { server } = createApp({ dbFile, firebaseStorage: mockFirebaseStorage });

  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();
  const baseUrl = `http://127.0.0.1:${port}`;
  const wsUrl = `ws://127.0.0.1:${port}/ws`;

  try {
    // 1. Health check
    const health = await req(baseUrl, 'GET', '/api/health');
    assert.strictEqual(health.status, 200);
    assert.strictEqual(health.json.ok, true);

    // 2. Superadmin login
    const adminLogin = await req(baseUrl, 'POST', '/api/auth/login', {
      username: 'superadmin',
      password: 'SuperAdmin@2026',
    });
    assert.strictEqual(adminLogin.status, 200);
    assert.strictEqual(adminLogin.json.user.role, 'superadmin');
    const adminToken = adminLogin.json.token;

    // 3. Superadmin creates two partner accounts (Ali & Malika)
    const u1 = await req(baseUrl, 'POST', '/api/admin/users', {
      username: 'ali',
      displayName: 'Ali',
      password: 'ali1234',
    }, adminToken);
    assert.strictEqual(u1.status, 201);

    const u2 = await req(baseUrl, 'POST', '/api/admin/users', {
      username: 'malika',
      displayName: 'Malika',
      password: 'malika1234',
      partnerId: u1.json.user.id,
      pairLabel: 'Ali & Malika',
    }, adminToken);
    assert.strictEqual(u2.status, 201);
    assert.ok(u2.json.pair);

    // 4. Users login
    const aliLogin = await req(baseUrl, 'POST', '/api/auth/login', {
      username: 'ali',
      password: 'ali1234',
    });
    const malikaLogin = await req(baseUrl, 'POST', '/api/auth/login', {
      username: 'malika',
      password: 'malika1234',
    });
    assert.strictEqual(aliLogin.status, 200);
    assert.strictEqual(malikaLogin.status, 200);

    // 5. Normal user cannot access superadmin API
    const forbidden = await req(baseUrl, 'POST', '/api/admin/users', {
      username: 'hacker',
      displayName: 'Hacker',
      password: 'pass1234',
    }, aliLogin.json.token);
    assert.strictEqual(forbidden.status, 403);

    // 5b. Opening a couple chat is superadmin-only; partners can never block/unpair
    const userInvite = await req(baseUrl, 'POST', '/api/pairs/invite', {
      targetUserId: adminLogin.json.user.id,
      label: 'Ruxsatsiz juftlik',
    }, aliLogin.json.token);
    assert.strictEqual(userInvite.status, 403, 'Normal users must not open new pair chats');
    const userPairDelete = await req(
      baseUrl,
      'DELETE',
      '/api/admin/pairs/pair_any',
      null,
      aliLogin.json.token
    );
    assert.strictEqual(userPairDelete.status, 403, 'Only superadmin can dissolve a pair');

    // 6. Connect Malika on built-in Node 22 WebSocket and verify real-time message + live partner location
    const wsEvents = [];
    const ws = new WebSocket(`${wsUrl}?token=${malikaLogin.json.token}`);
    await new Promise((resolve, reject) => {
      ws.addEventListener('open', resolve);
      ws.addEventListener('error', reject);
    });
    ws.addEventListener('message', (evt) => wsEvents.push(JSON.parse(String(evt.data))));

    // Ali sends a chat message
    const sent = await req(baseUrl, 'POST', `/api/chats/${u2.json.user.id}/messages`, {
      text: 'Salom Malika! Qayerdasan?',
    }, aliLogin.json.token);
    assert.strictEqual(sent.status, 201);

    // Ali sends background location update (Tashkent coordinates)
    const locRes = await req(baseUrl, 'POST', '/api/location', {
      lat: 41.2995,
      lng: 69.2401,
      accuracy: 8.5,
      speed: 3.2,
      battery: 84,
      isBackground: true,
    }, aliLogin.json.token);
    assert.strictEqual(locRes.status, 200);
    assert.strictEqual(locRes.json.location.isBackground, true);

    await new Promise((r) => setTimeout(r, 150));

    const gotMsg = wsEvents.find((e) => e.event === 'message' && e.message.text === 'Salom Malika! Qayerdasan?');
    const gotLoc = wsEvents.find((e) => e.event === 'location_update' && e.userId === u1.json.user.id);
    assert.ok(gotMsg, 'Malika should receive realtime chat message via WebSocket');
    assert.ok(gotLoc, 'Malika should receive Ali live location via WebSocket');
    assert.strictEqual(gotLoc.location.lat, 41.2995);

    // 7. Malika fetches Ali's location via REST
    const partnerLoc = await req(baseUrl, 'GET', `/api/location/${u1.json.user.id}`, null, malikaLogin.json.token);
    assert.strictEqual(partnerLoc.status, 200);
    assert.strictEqual(partnerLoc.json.location.lng, 69.2401);

    // 8. Permanent voice audio & photo stored in Firebase Storage (.pomeb) + .pomev vault backup + mood
    const voicePayload = Buffer.from('POMEB1_ENCRYPTED_M4A_AUDIO_BYTES').toString('base64');
    const audioRes = await req(baseUrl, 'POST', `/api/chats/${u2.json.user.id}/media`, {
      kind: 'audio',
      mimeType: 'application/octet-stream',
      dataBase64: voicePayload,
      durationSec: 6,
    }, aliLogin.json.token);
    assert.strictEqual(audioRes.status, 201);
    assert.strictEqual(audioRes.json.message.type, 'audio');
    assert.strictEqual(audioRes.json.message.permanent, true);
    assert.strictEqual(audioRes.json.storageBackend, 'firebase_storage');
    assert.ok(audioRes.json.firebasePath.endsWith('.pomeb'));
    assert.ok(mockCloudBucket.has(audioRes.json.firebasePath), 'Audio blob must exist in Firebase Storage');

    const downloaded = await req(baseUrl, 'GET', `/api/media/${audioRes.json.mediaId}`, null, malikaLogin.json.token);
    assert.strictEqual(downloaded.status, 200);
    assert.strictEqual(downloaded.json.storageBackend, 'firebase_storage');
    assert.strictEqual(downloaded.json.dataBase64, voicePayload);

    // Backup & restore single-file encrypted .pomev vault on Firebase Storage
    const fakeVaultB64 = Buffer.from('POMEV1\x00\x01ENCRYPTED_VAULT_CONTAINER').toString('base64');
    const backupRes = await req(baseUrl, 'POST', '/api/vault/backup', { dataBase64: fakeVaultB64 }, aliLogin.json.token);
    assert.strictEqual(backupRes.status, 200);
    assert.strictEqual(backupRes.json.storageBackend, 'firebase_storage');
    assert.ok(backupRes.json.firebasePath.endsWith('/pome_vault.pomev'));

    const restoreRes = await req(baseUrl, 'GET', '/api/vault/backup', null, aliLogin.json.token);
    assert.strictEqual(restoreRes.status, 200);
    assert.strictEqual(restoreRes.json.dataBase64, fakeVaultB64);

    const storageStatus = await req(baseUrl, 'GET', '/api/storage/status', null, aliLogin.json.token);
    assert.strictEqual(storageStatus.status, 200);
    assert.strictEqual(storageStatus.json.storage.configured, true);

    const moodRes = await req(baseUrl, 'POST', '/api/me/mood', { mood: 'Seni sog‘indim ❤️' }, aliLogin.json.token);
    assert.strictEqual(moodRes.status, 200);
    assert.strictEqual(moodRes.json.user.mood, 'Seni sog‘indim ❤️');

    // 9. Explicit Pair Consent Invite with clear terms
    const inviteRes = await req(baseUrl, 'POST', '/api/pairs/invite', {
      targetUserId: u2.json.user.id,
      label: 'Ochiq rozilik juftligi',
    }, adminToken);
    assert.strictEqual(inviteRes.status, 201);
    assert.ok(inviteRes.json.invite.termsSummary.length > 20);

    const pendingRes = await req(baseUrl, 'GET', '/api/pairs/invites', null, malikaLogin.json.token);
    assert.strictEqual(pendingRes.status, 200);
    assert.strictEqual(pendingRes.json.invites.length, 1);

    const acceptRes = await req(
      baseUrl,
      'POST',
      `/api/pairs/invites/${inviteRes.json.invite.id}/respond`,
      { accept: true },
      malikaLogin.json.token
    );
    assert.strictEqual(acceptRes.status, 200);
    assert.strictEqual(acceptRes.json.invite.status, 'accepted');

    // 10. Simulate phone complete power-off event
    const powerOff = await req(baseUrl, 'POST', '/api/location/power-off', {}, aliLogin.json.token);
    assert.strictEqual(powerOff.status, 200);
    assert.strictEqual(powerOff.json.location.devicePoweredOff, true);
    assert.strictEqual(powerOff.json.location.isBackground, false);

    // 11. Consent-based foreground camera request flow (Ali requests -> Malika must approve first)
    const aliWsEvents = [];
    const aliWs = new WebSocket(`${wsUrl}?token=${aliLogin.json.token}`);
    await new Promise((resolve, reject) => {
      aliWs.addEventListener('open', resolve);
      aliWs.addEventListener('error', reject);
    });
    aliWs.addEventListener('message', (evt) => aliWsEvents.push(JSON.parse(String(evt.data))));

    const camSessionId = 'cam_test_001';
    aliWs.send(JSON.stringify({
      event: 'camera_request',
      partnerId: u2.json.user.id,
      sessionId: camSessionId,
    }));
    await new Promise((r) => setTimeout(r, 100));

    const gotCamReq = wsEvents.find((e) => e.event === 'camera_request' && e.sessionId === camSessionId);
    assert.ok(gotCamReq, 'Malika should receive explicit camera_request from Ali');

    // Frames sent BEFORE approval MUST be blocked by server!
    ws.send(JSON.stringify({
      event: 'camera_frame',
      sessionId: camSessionId,
      frameBase64: Buffer.from('UNAPPROVED_FRAME').toString('base64'),
    }));
    await new Promise((r) => setTimeout(r, 80));
    assert.strictEqual(
      aliWsEvents.some((e) => e.event === 'camera_frame'),
      false,
      'Camera frames MUST NOT relay before explicit camera_accept'
    );

    // Malika explicitly approves
    ws.send(JSON.stringify({
      event: 'camera_accept',
      sessionId: camSessionId,
    }));
    await new Promise((r) => setTimeout(r, 80));
    assert.ok(
      aliWsEvents.some((e) => e.event === 'camera_accept' && e.sessionId === camSessionId),
      'Ali should receive camera_accept after Malika approves'
    );

    // After explicit approval, live frame relays cleanly
    const sampleFrame = Buffer.from('APPROVED_JPEG_FRAME').toString('base64');
    ws.send(JSON.stringify({
      event: 'camera_frame',
      sessionId: camSessionId,
      frameBase64: sampleFrame,
    }));
    await new Promise((r) => setTimeout(r, 80));
    const gotFrame = aliWsEvents.find((e) => e.event === 'camera_frame' && e.sessionId === camSessionId);
    assert.ok(gotFrame, 'Ali should receive live frame after approval');
    assert.strictEqual(gotFrame.frameBase64, sampleFrame);

    // Malika stops camera (e.g., app goes to background or taps Stop)
    ws.send(JSON.stringify({
      event: 'camera_stop',
      sessionId: camSessionId,
      reason: 'app_backgrounded',
    }));
    await new Promise((r) => setTimeout(r, 80));
    const gotStop = aliWsEvents.find((e) => e.event === 'camera_stop' && e.sessionId === camSessionId);
    assert.ok(gotStop, 'Ali should be notified immediately when camera stops');
    assert.strictEqual(gotStop.reason, 'app_backgrounded');

    // Frames sent AFTER stop MUST be blocked
    const frameCountBefore = aliWsEvents.filter((e) => e.event === 'camera_frame').length;
    ws.send(JSON.stringify({
      event: 'camera_frame',
      sessionId: camSessionId,
      frameBase64: sampleFrame,
    }));
    await new Promise((r) => setTimeout(r, 80));
    assert.strictEqual(
      aliWsEvents.filter((e) => e.event === 'camera_frame').length,
      frameCountBefore,
      'Frames after camera_stop must be blocked'
    );

    // 12. Time-limited (15-day) camera consent: Malika grants -> Ali auto-connects
    // without a per-session accept. Status is persisted as "allowed".
    const grantRes = await req(baseUrl, 'POST', '/api/camera/consent', {
      partnerId: aliLogin.json.user.id,
      days: 15,
    }, malikaLogin.json.token);
    assert.strictEqual(grantRes.status, 200);
    assert.strictEqual(grantRes.json.consent.status, 'allowed');
    assert.ok(grantRes.json.consent.allowedUntil, 'Consent must have an allowedUntil TTL');
    assert.ok(
      Date.parse(grantRes.json.consent.allowedUntil) > Date.now() + 14 * 24 * 60 * 60 * 1000,
      '15-day consent must be valid for ~15 days'
    );

    const consentsRes = await req(baseUrl, 'GET', '/api/camera/consents', null, malikaLogin.json.token);
    const myConsentRow = consentsRes.json.consents.find((c) => c.partnerId === aliLogin.json.user.id);
    assert.ok(myConsentRow && myConsentRow.mine, 'Consent row must be visible to the owner');
    assert.strictEqual(myConsentRow.mine.status, 'allowed', 'Persisted consent status must be "allowed"');
    assert.strictEqual(myConsentRow.mine.active, true);
    assert.strictEqual(myConsentRow.partner, null, 'Ali has not granted consent back');

    const autoSessionId = 'cam_auto_002';
    aliWs.send(JSON.stringify({
      event: 'camera_request',
      partnerId: u2.json.user.id,
      sessionId: autoSessionId,
    }));
    await new Promise((r) => setTimeout(r, 100));
    assert.ok(
      wsEvents.some((e) => e.event === 'camera_auto_connect' && e.sessionId === autoSessionId),
      'Consent owner must receive auto-connect event without prompt'
    );
    assert.ok(
      aliWsEvents.some((e) => e.event === 'camera_auto_connect' && e.sessionId === autoSessionId),
      'Requester must receive auto-approval from active consent'
    );

    // No per-session accept is required: owner frames relay immediately
    ws.send(JSON.stringify({
      event: 'camera_frame',
      sessionId: autoSessionId,
      frameBase64: sampleFrame,
    }));
    await new Promise((r) => setTimeout(r, 80));
    assert.ok(
      aliWsEvents.some((e) => e.event === 'camera_frame' && e.sessionId === autoSessionId),
      'Consent-based session should relay frames without explicit accept'
    );

    // Live PCM16 microphone chunk relays only for the approved consent session
    const audioPayload = Buffer.from('PCM16_AUDIO_CHUNK_TEST').toString('base64');
    ws.send(JSON.stringify({
      event: 'camera_audio',
      sessionId: autoSessionId,
      audioBase64: audioPayload,
    }));
    await new Promise((r) => setTimeout(r, 80));
    const gotAudio = aliWsEvents.find(
      (e) => e.event === 'camera_audio' && e.sessionId === autoSessionId
    );
    assert.ok(gotAudio, 'Requester must receive live microphone audio chunks');
    assert.strictEqual(gotAudio.audioBase64, audioPayload);

    // Requester may ask the consenting owner to switch front/back lens
    aliWs.send(JSON.stringify({
      event: 'camera_switch',
      partnerId: u2.json.user.id,
      sessionId: autoSessionId,
      lens: 'back',
    }));
    await new Promise((r) => setTimeout(r, 80));
    const gotSwitch = wsEvents.find(
      (e) => e.event === 'camera_switch' && e.sessionId === autoSessionId
    );
    assert.ok(gotSwitch, 'Camera owner must receive remote lens switch command');
    assert.strictEqual(gotSwitch.lens, 'back');

    // A retry must replace a stale session instead of being silently swallowed
    const retrySessionId = 'cam_auto_002b';
    aliWs.send(JSON.stringify({
      event: 'camera_request',
      partnerId: u2.json.user.id,
      sessionId: retrySessionId,
    }));
    await new Promise((r) => setTimeout(r, 100));
    assert.ok(
      aliWsEvents.some((e) => e.event === 'camera_auto_connect' && e.sessionId === retrySessionId),
      'Retry must auto-connect even if an old session is still open'
    );
    assert.ok(
      wsEvents.some(
        (e) =>
          e.event === 'camera_stop' &&
          e.sessionId === autoSessionId &&
          e.reason === 'session_replaced'
      ),
      'Old session must be closed when the request is retried'
    );

    // Revocation ends auto sessions immediately and restores explicit approval
    const revokeRes = await req(baseUrl, 'POST', '/api/camera/consent/revoke', {
      partnerId: aliLogin.json.user.id,
    }, malikaLogin.json.token);
    assert.strictEqual(revokeRes.status, 200);
    await new Promise((r) => setTimeout(r, 80));
    assert.ok(
      aliWsEvents.some(
        (e) =>
          e.event === 'camera_stop' &&
          e.sessionId === retrySessionId &&
          e.reason === 'consent_revoked'
      ),
      'Revoking consent must stop auto-approved sessions'
    );

    const afterRevokeSessionId = 'cam_auto_003';
    aliWs.send(JSON.stringify({
      event: 'camera_request',
      partnerId: u2.json.user.id,
      sessionId: afterRevokeSessionId,
    }));
    await new Promise((r) => setTimeout(r, 100));
    assert.ok(
      wsEvents.some(
        (e) => e.event === 'camera_request' && e.sessionId === afterRevokeSessionId
      ),
      'After revoke, explicit approval must be required again'
    );

    aliWs.close();
    ws.close();
    console.log('ALL BACKEND TESTS PASSED!');
  } finally {
    server.close();
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
}

runTests().catch((err) => {
  console.error('TEST FAILED:', err);
  process.exit(1);
});
