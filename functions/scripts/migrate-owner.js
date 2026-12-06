// Mise à niveau des documents après déploiement. Pose `ownerUid` (uid de ADMIN_EMAIL) sur les comptes, poireaux,
// combats, analyses et publications (copiées de publications.json, lues par archive.ts publicationsOf) qui n'en ont pas encore, et `usNames` sur les combats résumés qui ne l'ont pas. Idempotente (ne touche que les documents sans propriétaire). Lancée après le
// déploiement, pour rattraper aussi ce que les anciennes Functions auraient écrit pendant celui-ci.
const { initializeApp } = require("firebase-admin/app");
const { getAuth } = require("firebase-admin/auth");
const { getFirestore, FieldValue } = require("firebase-admin/firestore");

async function main() {
  initializeApp({ projectId: process.env.PROJECT_ID });
  const db = getFirestore();
  let user;
  try {
    user = await getAuth().getUserByEmail(process.env.ADMIN_EMAIL);
  } catch (e) {
    if (e.code === "auth/user-not-found") return console.log("::warning::Compte admin introuvable : migration reportée.");
    throw e;
  }
  if (user.customClaims?.admin !== true) throw new Error("ADMIN_EMAIL ne porte pas le claim admin : migration arrêtée.");
  const uid = user.uid;
  for (const name of ["accounts", "leeks", "fights", "analyses", "publications"]) {
    const docs = (await db.collection(name).get()).docs.filter((d) => !d.get("ownerUid"));
    for (let i = 0; i < docs.length; i += 400) {
      const batch = db.batch();
      for (const d of docs.slice(i, i + 400)) batch.update(d.ref, { ownerUid: d.get("uid") ?? uid, uid: FieldValue.delete() });
      await batch.commit();
    }
    if (docs.length) console.log(`${name} : ${docs.length} documents rattachés à l'administrateur.`);
  }
  // Combats résumés avant l'ajout de usNames (historique d'un poireau) : noms de nos poireaux.
  const old = (await db.collection("fights").where("status", "==", "done").get()).docs.filter((d) => !d.get("usNames"));
  for (let i = 0; i < old.length; i += 400) {
    const batch = db.batch();
    for (const d of old.slice(i, i + 400)) batch.update(d.ref, { usNames: (d.get("us") ?? []).map((l) => l.name) });
    await batch.commit();
  }
  if (old.length) console.log(`fights : ${old.length} combats complétés (usNames).`);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
