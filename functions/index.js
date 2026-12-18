// SafeHer cloud functions. Deploying them needs the Blaze plan.
const { onDocumentCreated } = require('firebase-functions/v2/firestore');
const { onSchedule } = require('firebase-functions/v2/scheduler');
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
