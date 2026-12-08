// Mise à niveau après déploiement : un combat qui porte encore son rapport complet (`fights/{id}.fightReport`, écrit avant
// le rangement à part) le voit déplacé, sans perte, dans `fightReports/{id}` ; le combat ne garde que le résumé
// (`reportSummary`, functions/src/fightReport.ts). Idempotente : un combat déjà résumé n'est pas réécrit.
// Un combat sans `ownerUid` est ignoré. Chaque combat est
// écrit à part, à condition de ne pas avoir changé depuis sa lecture (une analyse concurrente l'emporte).
// Lit functions/lib : lancée après la compilation des Functions (predeploy de firebase.json).
const { initializeApp } = require("firebase-admin/app");
const { getFirestore, FieldPath, FieldValue } = require("firebase-admin/firestore");
const { isReportSummary, reportSummary } = require("../lib/fightReport.js");

const PAGE = 200;
const PARALLEL = 10;

async function main() {
  initializeApp({ projectId: process.env.PROJECT_ID });
  const db = getFirestore();
  let last = null;
  let moved = 0;
  let failed = 0;
  let skipped = 0;
  for (;;) {
    let q = db.collection("fights").orderBy(FieldPath.documentId()).select("fightReport", "ownerUid", "farmerId").limit(PAGE);
    if (last) q = q.startAfter(last);
    const docs = (await q.get()).docs;
    if (!docs.length) break;
    last = docs[docs.length - 1];
    const todo = docs.filter((d) => {
      const r = d.get("fightReport");
      if (!r || typeof r !== "object" || isReportSummary(r)) return false;
      // Sans propriétaire, le rapport rangé à part ne serait lisible par personne : laissé dans le combat, compté.
      if (!d.get("ownerUid")) {
        skipped++;
        return false;
      }
      return true;
    });
    for (let i = 0; i < todo.length; i += PARALLEL) {
      const results = await Promise.allSettled(todo.slice(i, i + PARALLEL).map(async (d) => {
        const report = d.get("fightReport");
        const batch = db.batch();
        batch.update(d.ref, { fightReport: reportSummary(report) }, { lastUpdateTime: d.updateTime });
        batch.set(db.doc(`fightReports/${d.id}`), {
          ownerUid: d.get("ownerUid"), fightId: Number(d.id), farmerId: d.get("farmerId") ?? null, report,
          updatedAt: FieldValue.serverTimestamp(),
        });
        await batch.commit();
      }));
      results.forEach((r, k) => {
        if (r.status === "fulfilled") moved++;
        else {
          failed++;
          console.error(`Combat ${todo[i + k].id} : rapport non déplacé`, r.reason?.message ?? r.reason);
        }
      });
    }
  }
  console.log(`fightReports : ${moved} rapports complets déplacés hors des combats, ${failed} en échec, ${skipped} ignorés (sans propriétaire).`);
  if (failed) console.log("::warning::Des rapports n'ont pas été déplacés : relancer le déploiement ou ce script.");
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
