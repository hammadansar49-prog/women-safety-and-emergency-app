// SafeHer cloud functions. Deploying them needs the Blaze plan.
const { onDocumentCreated } = require('firebase-functions/v2/firestore');
const { onSchedule } = require('firebase-functions/v2/scheduler');
const { onCall, HttpsError } = require('firebase-functions/v2/https');
const { getAuth } = require('firebase-admin/auth');
const { defineSecret, defineString } = require('firebase-functions/params');
const crypto = require('crypto');
const { initializeApp } = require('firebase-admin/app');
const { getFirestore, FieldValue } = require('firebase-admin/firestore');

initializeApp();

// --- Username Bloom filter --------------------------------------------------
// Same hashing as lib/bloom_filter.dart: FNV-1a (32 bit) over UTF-8 with two
// seeds, position i = (h1 + i * h2) mod m.
const BITS = 1 << 20; // 1,048,576 bits = 128 KB, good for ~80k names at <1% misses
const K = 7;

function fnv(bytes, seed) {
  let h = seed >>> 0;
  for (const b of bytes) {
    h = (h ^ b) >>> 0;
    h = Math.imul(h, 0x01000193) >>> 0;
  }
  return h;
}

function positions(name) {
  const bytes = Buffer.from(name, 'utf8');
  const h1 = fnv(bytes, 0x811c9dc5);
  const h2 = (fnv(bytes, 0x9747b28c) | 1) >>> 0;
  const out = [];
  for (let i = 0; i < K; i++) out.push((h1 + i * h2) % BITS);
  return out;
}

// Every new reserved username is added to meta/usernames. Clients read that one
// document and use it only as a hint; the sign-up transaction stays the judge.
exports.addUsernameToFilter = onDocumentCreated('usernames/{name}', async (event) => {
  const db = getFirestore();
  const ref = db.doc('meta/usernames');
  await db.runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    const bits = snap.exists
      ? Buffer.from(snap.get('bits'), 'base64')
      : Buffer.alloc(BITS / 8);
    for (const p of positions(event.params.name)) bits[p >> 3] |= 1 << (p & 7);
    tx.set(ref, {
      bits: bits.toString('base64'),
      k: K,
      count: (snap.get('count') || 0) + 1,
      updatedAt: new Date().toISOString(),
    });
  });
});

// --- SOS push -----------------------------------------------------------------
// When an alert is created for a buddy, wake their phone. The notification
// carries no location; the app fetches that itself once opened.
const { getMessaging } = require('firebase-admin/messaging');

// Errors that are worth trying again; anything else would fail the same way.
const TRANSIENT = new Set([
  'messaging/internal-error',
  'messaging/server-unavailable',
  'messaging/quota-exceeded',
  'messaging/unavailable',
]);

// retry: a transient failure rethrows so Cloud Functions runs this again. An
// SOS that silently never arrives is the worst outcome this app can have.
// Sends one SOS notification to every phone of the alert's recipient.
// Returns how many phones FCM accepted; throws if all failed transiently.
async function pushToRecipient(alert, title, body) {
  const db = getFirestore();
  // Every phone of the recipient, plus the legacy single-token document.
  const [legacy, devices] = await Promise.all([
    db.doc(`pushTokens/${alert.recipient}`).get(),
    db.collection(`pushTokens/${alert.recipient}/devices`).get(),
  ]);
  const targets = devices.docs.map((d) => ({ ref: d.ref, token: d.get('token') }));
  if (legacy.exists && legacy.get('token')) {
    targets.push({ ref: legacy.ref, token: legacy.get('token') });
  }
  let delivered = 0;
  let transient = null;
  await Promise.all(targets.map(async ({ ref, token }) => {
    try {
      await getMessaging().send({
        token,
        notification: { title, body },
        data: { type: 'sos', eventId: String(alert.eventId) },
        android: { priority: 'high', ttl: 600000, notification: { channelId: 'sos_alerts' } },
      });
      delivered++;
    } catch (e) {
      // A dead token is removed so it is not tried again.
      if (e.code === 'messaging/registration-token-not-registered') {
        await ref.delete();
      } else if (TRANSIENT.has(e.code)) {
        transient = e;
      } else {
        console.error('SOS push failed', alert.eventId, e.code || e);
      }
    }
  }));
  if (!delivered && transient) throw transient;
  return delivered;
}

// retry: a transient failure rethrows so Cloud Functions runs this again. An
// SOS that silently never arrives is the worst outcome this app can have.
exports.pushSosAlert = onDocumentCreated(
  { document: 'sosAlerts/{id}', retry: true },
  async (event) => {
    const alert = event.data && event.data.data();
    if (!alert || alert.status !== 'active' || alert.pushedAt) return;
    // A retried event older than 10 minutes is no longer useful as a wake-up.
    if (Date.now() - Date.parse(event.time) > 10 * 60 * 1000) return;
    const checkin = alert.reason === 'checkin';
    const delivered = await pushToRecipient(
      alert,
      checkin ? `${alert.sender} missed a safety check-in` : `${alert.sender} needs help`,
      checkin
        ? 'They did not confirm they are safe. Call them or check on them.'
        : 'Tap to see their live location.',
    );
    if (delivered) {
      // Recorded server side only, so the sender can see it reached FCM.
      await event.data.ref.update({ pushedAt: new Date().toISOString() });
    }
  },
);

// --- Missed check-ins ----------------------------------------------------------
// A check-in two minutes past due (the app normally raises the SOS itself at
// due time and deletes the check-in) becomes an SOS to every buddy who still
// approves it.
const CHECKIN_GRACE_MS = 2 * 60 * 1000;

async function fireMissedCheckIns(db, now) {
  const due = await db.collection('checkIns')
    .where('due', '<=', new Date(now - CHECKIN_GRACE_MS))
    .get();
  await Promise.all(due.docs.map(async (doc) => {
    const sender = doc.id;
    const to = Array.isArray(doc.get('to')) ? doc.get('to') : [];
    // Delete first, so an error below can never fire it twice.
    await doc.ref.delete();
    const eventId = `checkin${now}`;
    await Promise.all(to.map(async (recipient) => {
      const link = await db.doc(`sosLinks/${sender}__${recipient}`).get();
      if (!link.exists || link.get('status') !== 'approved') return;
      await db.doc(`sosAlerts/${eventId}_${recipient}`).set({
        sender,
        recipient,
        eventId,
        status: 'active',
        reason: 'checkin',
        createdAt: FieldValue.serverTimestamp(),
      });
    }));
  }));
}

// --- Reminders ----------------------------------------------------------------
// A buddy who has not opened an alert after 2 minutes is pushed again, up to
// three times, two minutes apart.
const REMIND_AFTER_MS = 2 * 60 * 1000;
const MAX_REMINDERS = 3;

exports.remindUnseenSos = onSchedule('every 1 minutes', async () => {
  const db = getFirestore();
  const now = Date.now();
  await fireMissedCheckIns(db, now);
  // Only recent alerts can still need a reminder; an SOS left "active" by a
  // phone that died must not be re-read every minute forever.
  const since = new Date(now - (MAX_REMINDERS + 1) * REMIND_AFTER_MS);
  const active = await db.collection('sosAlerts')
    .where('status', '==', 'active')
    .where('createdAt', '>=', since)
    .get();
  await Promise.all(active.docs.map(async (doc) => {
    const alert = doc.data();
    if (alert.response) return;
    const reminders = alert.reminders || 0;
    if (reminders >= MAX_REMINDERS) return;
    const created = alert.createdAt && alert.createdAt.toMillis
      ? alert.createdAt.toMillis()
      : now;
    if (now - created < REMIND_AFTER_MS * (reminders + 1)) return;
    try {
      await pushToRecipient(
        alert,
        `${alert.sender} still needs help`,
        'You have not opened this SOS yet. Tap to see where they are.',
      );
    } catch (e) {
      console.error('SOS reminder failed', alert.eventId, e.code || e);
    }
    await doc.ref.update({ reminders: reminders + 1 });
  }));
});

// --- Lost signal ---------------------------------------------------------------
// An SOS whose phone stops sending location for 10 minutes (dead battery,
// no signal, phone taken) is never ended by the server: only the sender can
// end it. Buddies are pushed once that contact was lost, and the flag clears
// when the phone is heard from again.
const LOST_AFTER_MS = 10 * 60 * 1000;

exports.flagLostSosSignal = onSchedule('every 5 minutes', async () => {
  const db = getFirestore();
  const now = Date.now();
  const active = await db.collection('sosAlerts')
    .where('status', '==', 'active')
    .where('createdAt', '>=', new Date(now - 24 * 60 * 60 * 1000))
    .get();
  await Promise.all(active.docs.map(async (doc) => {
    const a = doc.data();
    const loc = Date.parse(a.locAt || '');
    const created = a.createdAt && a.createdAt.toMillis ? a.createdAt.toMillis() : now;
    const heard = Number.isNaN(loc) ? created : Math.max(loc, created);
    const lost = now - heard > LOST_AFTER_MS;
    if (lost && !a.signalLost) {
      await doc.ref.update({ signalLost: true, lostAt: FieldValue.serverTimestamp() });
      try {
        await pushToRecipient(
          a,
          `Lost contact with ${a.sender}`,
          'Their phone stopped sending location during an SOS. Call them or the police.',
        );
      } catch (e) {
        console.error('lost-signal push failed', a.eventId, e.code || e);
      }
    } else if (!lost && a.signalLost) {
      await doc.ref.update({ signalLost: false });
    }
  }));
});

// --- Username sign-in ------------------------------------------------------
// The email behind a username is private (the public usernames/{name} doc
// holds only the uid). The server looks the email up, checks the password
// with Firebase Auth's own REST endpoint, and returns a custom token.
// Failures are counted per username: 5 within 15 minutes locks that name
// for 15 minutes, so the endpoint cannot be used to brute-force a password.
// The web API key is public by design (it ships inside the app).
const WEB_API_KEY = 'AIzaSyACvXO8RLwlLRQznArRRap2rZHpDoL87CE';
const MAX_FAILS = 5;
const LOCK_MS = 15 * 60 * 1000;

exports.loginWithUsername = onCall({ enforceAppCheck: false }, async (req) => {
  const username = String(req.data?.username ?? '').trim().toLowerCase();
  const password = String(req.data?.password ?? '');
  const bad = new HttpsError('permission-denied', 'wrong credentials');
  if (!/^[a-z0-9_]{3,20}$/.test(username) || !password || password.length > 4096) throw bad;

  const db = getFirestore();
  const failRef = db.doc(`loginFails/${username}`);
  const now = Date.now();
  const fails = (await failRef.get()).data();
  if (fails && fails.count >= MAX_FAILS && now - fails.first < LOCK_MS) {
    throw new HttpsError('resource-exhausted', 'locked');
  }
  const recordFail = () =>
    db.runTransaction(async (tx) => {
      const d = (await tx.get(failRef)).data();
      const fresh = !d || now - d.first >= LOCK_MS;
      tx.set(failRef, { first: fresh ? now : d.first, count: fresh ? 1 : d.count + 1 });
    });

  const nameDoc = (await db.doc(`usernames/${username}`).get()).data();
  let email = null;
  if (nameDoc?.uid) {
    try {
      email = (await getAuth().getUser(nameDoc.uid)).email ?? null;
    } catch (_) {}
  }
  if (!email) {
    await recordFail();
    throw bad;
  }
  const res = await fetch(
    `https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=${WEB_API_KEY}`,
    {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ email, password, returnSecureToken: false }),
    },
  );
  if (!res.ok) {
    const code = (await res.json().catch(() => ({})))?.error?.message ?? '';
    if (code.startsWith('TOO_MANY_ATTEMPTS')) throw new HttpsError('resource-exhausted', 'locked');
    if (res.status >= 500) throw new HttpsError('unavailable', 'auth unavailable');
    await recordFail();
    throw bad;
  }
  await failRef.delete().catch(() => {});
  // Old accounts stored the email in the public doc; strip it on first use.
  if (nameDoc.email !== undefined) {
    await db.doc(`usernames/${username}`).update({ email: FieldValue.delete() });
  }
  return { token: await getAuth().createCustomToken(nameDoc.uid) };
});

// --- TURN relay credentials ----------------------------------------------------
// Calls and the SOS live camera need a TURN relay on mobile networks behind
// carrier NAT. Works with any relay that uses the standard time-limited
// "TURN REST" credentials (coturn's use-auth-secret / static-auth-secret):
//   firebase functions:secrets:set TURN_SECRET      (the relay's shared secret)
//   TURN_URLS in functions/.env, e.g. turn:turn.example.com:3478,turns:turn.example.com:5349
// Until both are set this returns no relay and the app stays on STUN only.
const TURN_SECRET = defineSecret('TURN_SECRET');
const TURN_URLS = defineString('TURN_URLS', { default: '' });
const TURN_TTL_S = 6 * 60 * 60;

exports.turnCredentials = onCall({ secrets: [TURN_SECRET] }, (req) => {
  if (!req.auth) throw new HttpsError('unauthenticated', 'sign in first');
  const urls = TURN_URLS.value().split(',').map((u) => u.trim()).filter(Boolean);
  let secret = '';
  try { secret = TURN_SECRET.value(); } catch (_) {}
  if (!urls.length || !secret) return { urls: [] };
  const username = `${Math.floor(Date.now() / 1000) + TURN_TTL_S}:${req.auth.uid}`;
  const credential = crypto.createHmac('sha1', secret).update(username).digest('base64');
  return { urls, username, credential, ttl: TURN_TTL_S };
});
