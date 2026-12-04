// Importe les combats archivés de Leekwars-AIs (LWGarden/Data) dans Firestore : résumé dans `fights`, détail et journaux
// complets dans `fightRaw` (seulement ce qui manque), publications dans `publications`.
// Usage : node functions/scripts/import-archive.js <dossier LWGarden/Data>. Lancé par le workflow « Import des combats ».
// Idempotent : un combat déjà présent est mis à jour (résumé, version, indicateurs), son champ `source` n'est jamais écrasé.
// Un dossier `<id>--<fermier>` est le même combat vu par un second de nos comptes : seul son journal est rangé.
const fs = require("node:fs");
const path = require("node:path");
const { initializeApp } = require("firebase-admin/app");
const { getFirestore } = require("firebase-admin/firestore");
const { getAuth } = require("firebase-admin/auth");
const { summarizeFight } = require("../lib/fights.js");
const { loadCostOf, safeIndicators } = require("../lib/analysis.js");
const { saveFightRaw, saveLogsRaw } = require("../lib/rawStore.js");

const readJson = (file) => (fs.existsSync(file) ? JSON.parse(fs.readFileSync(file, "utf8")) : null);

async function main() {
  const data = process.argv[2];
  if (!data) throw new Error("Dossier LWGarden/Data manquant.");
  initializeApp({ projectId: process.env.PROJECT_ID });
  const db = getFirestore();

  // L'archive Garden vient des comptes de l'administrateur : seuls ses fermiers comptent comme « nous ».
  const admin = await getAuth().getUserByEmail(process.env.ADMIN_EMAIL);
  if (admin.customClaims?.admin !== true) throw new Error("ADMIN_EMAIL ne porte pas le claim admin.");
  const accounts = (await db.collection("accounts").where("ownerUid", "==", admin.uid).get()).docs.map((d) => d.data());
  const ourFarmers = new Set(accounts.map((a) => a.farmerId));
  const nameOf = new Map(accounts.map((a) => [a.farmerId, a.name]));
  if (!ourFarmers.size) throw new Error("Aucun compte dans Firestore : ajoute les comptes dans l'app d'abord.");
  // Coûts en PT par template, pour les indicateurs de combat (J8) calculés sur les actions archivées.
  const costOf = await loadCostOf();

  // Version d'IA d'un combat (`number` : numéro de version lisible, publications depuis le 3 décembre 2026) : dernière publication du compte avant le combat (sinon, dernière publication tous comptes).
  const rawPubs = JSON.parse(fs.readFileSync(path.join(data, "publications.json"), "utf8"));
  // Publications complètes (lues par l'export et les analyses), un document par compte et commit.
  for (let i = 0; i < rawPubs.length; i += 400) {
    const batch = db.batch();
    for (const p of rawPubs.slice(i, i + 400)) batch.set(db.doc(`publications/${p.account}-${p.id}`), p, { merge: true });
    await batch.commit();
  }
  const pubs = rawPubs
    .map((p) => ({
      account: p.account, at: p.published_at, commit: p.commit.slice(0, 7), number: Number.isInteger(p.number) ? p.number : null,
      subject: p.subject, version: (p.message.split("\n").find((l) => l.startsWith("Version:")) || "").slice(8).trim() || null,
    }))
    .sort((a, b) => a.at - b.at);
  const versionAt = (account, at) => {
    let own = null, any = null;
    for (const p of pubs) {
      if (p.at > at) break;
      any = p;
      if (p.account === account) own = p;
    }
    const p = own || any;
    return p ? { commit: p.commit, number: p.number, subject: p.subject, version: p.version, publishedAt: p.at } : null;
  };

  const dir = path.join(data, "fights");
  const all = fs.readdirSync(dir).filter((d) => fs.existsSync(path.join(dir, d, "fight.json")));
  const ids = all.filter((d) => !d.includes("--"));
  let written = 0, skipped = 0;
  for (let i = 0; i < ids.length; i += 200) {
    const chunk = ids.slice(i, i + 200);
    const refs = chunk.map((id) => db.doc(`fights/${id}`));
    const existing = await db.getAll(...refs);
    const batch = db.batch();
    chunk.forEach((id, k) => {
      const f = JSON.parse(fs.readFileSync(path.join(dir, id, "fight.json"), "utf8"));
      const s = summarizeFight(f, ourFarmers);
      if (!s.us.length) { skipped++; return; }
      const farmerId = s.us[0].farmerId;
      const doc = {
        ...s, status: "done", farmerId, archived: true, aiVersion: versionAt(nameOf.get(farmerId), f.date),
        indicators: safeIndicators(f, s.usNames, costOf),
      };
      if (!existing[k].exists) doc.source = "archive";
      if (!existing[k].get("ownerUid")) doc.ownerUid = admin.uid; // un combat déjà attribué garde son propriétaire
      batch.set(refs[k], doc, { merge: true });
      written++;
    });
    await batch.commit();
  }
  console.log(`Combats importés : ${written} ; ignorés (aucun de nos comptes) : ${skipped}.`);

  // Détail et journaux complets : seulement ce qui n'est pas encore rangé.
  let fightsSaved = 0, logsSaved = 0, failed = 0;
  for (let i = 0; i < all.length; i += 50) {
    const chunk = all.slice(i, i + 50);
    const raws = await db.getAll(...chunk.map((d) => db.doc(`fightRaw/${d.split("--")[0]}`)));
    await Promise.all(chunk.map(async (d, k) => {
      try {
        const id = Number(d.split("--")[0]);
        const meta = readJson(path.join(dir, d, "meta.json")) || {};
        if (!raws[k].get("fight") && !d.includes("--")) {
          if (await saveFightRaw(readJson(path.join(dir, d, "fight.json")), "archive")) fightsSaved++;
        }
        const farmer = Number(meta.farmer_id);
        const logs = readJson(path.join(dir, d, "logs.json"));
        if (logs && Number.isInteger(farmer) && !(raws[k].get("logsFarmers") || []).includes(farmer)) {
          if (await saveLogsRaw(id, farmer, logs, "archive")) logsSaved++;
        }
      } catch (e) {
        failed++;
        console.error(`Combat ${d} : détail ou journal non rangé`, e);
      }
    }));
  }
  console.log(`Rangés : ${fightsSaved} détails, ${logsSaved} journaux ; échecs : ${failed}. Publications : ${rawPubs.length}.`);
  if (failed) process.exitCode = 1;
}

main().catch((e) => { console.error(e); process.exit(1); });
