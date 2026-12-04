// Pose le claim admin sur le compte ADMIN_EMAIL et note son uid dans `config/admin` (lu par l'export des combats, sans accès
// client). Idempotent. Lancé par le workflow de déploiement.
const { initializeApp } = require("firebase-admin/app");
const { getAuth } = require("firebase-admin/auth");
const { getFirestore } = require("firebase-admin/firestore");

async function main() {
  const email = process.env.ADMIN_EMAIL;
  initializeApp({ projectId: process.env.PROJECT_ID });
  let user;
  try {
    user = await getAuth().getUserByEmail(email);
  } catch (e) {
    if (e.code === "auth/user-not-found") {
      console.log("::warning::Compte admin introuvable : connecte-toi une fois dans l'app, puis relance le workflow.");
      return;
    }
    throw e;
  }
  await getFirestore().doc("config/admin").set({ uid: user.uid }, { merge: true });
  if (user.customClaims?.admin === true) {
    console.log("Claim admin déjà posé.");
    return;
  }
  await getAuth().setCustomUserClaims(user.uid, { ...user.customClaims, admin: true });
  console.log("Claim admin posé. Déconnecte-toi puis reconnecte-toi dans l'app.");
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
