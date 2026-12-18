// One-off cleanup: removes the email field that older builds wrote into the
// public usernames/{name} docs. Run once with admin credentials:
//   cd functions && GOOGLE_APPLICATION_CREDENTIALS=key.json node scripts/strip-username-emails.js
const { initializeApp } = require('firebase-admin/app');
const { getFirestore, FieldValue } = require('firebase-admin/firestore');

initializeApp();
(async () => {
  const db = getFirestore();
  const snap = await db.collection('usernames').get();
  let n = 0;
  const writer = db.bulkWriter();
  for (const d of snap.docs) {
    if (d.get('email') !== undefined) {
      writer.update(d.ref, { email: FieldValue.delete() });
      n++;
    }
  }
  await writer.close();
  console.log(`Stripped email from ${n} of ${snap.size} username docs.`);
})();
