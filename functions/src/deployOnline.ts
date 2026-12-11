/**
 * Versions en ligne (ADR-003), en lecture seule :
 * - `listVersions` : versions publiées de l'appelant (toutes origines), pour choisir un retour arrière ;
 * - `checkOnline` : contrôle de conformité contre le site, par compte : `DEPLOYED.ts` annonce-t-il la version que HQ croit
 *   en ligne ? Deux requêtes Leek Wars par compte (`ai/get-farmer-tree`, `ai/read` du seul `DEPLOYED.ts`), plus une
 *   connexion si la session du compte a expiré.
 * Publications relues dans `publications.json` avant de répondre (`syncPublications`), comme `deployStatus`.
 */
import { onCall } from "firebase-functions/v2/https";
import { requireMember } from "./access";
import { ACCOUNTS_KEY } from "./crypto";
import { LEEKWARS_GITHUB_TOKEN, quota, readPublications, repoOf } from "./github";
import { lwAuth } from "./session";
import { toHttps } from "./fights";
import { isReleaseFile, remoteTree } from "./hqDeploy";
import { type Announced, conformity, parseDeployedVersion } from "./deployRelease";
import { deployingMessage } from "./deployLock";
import {
  type Account, MAX_ACCOUNTS, accountsOf, buildOf, latestByAccount, parseAccounts, publicationsOf, syncPublications, versionsList,
} from "./deployVersions";

/** Publications de l'appelant à jour (dépôt d'IA relu s'il en a un). */
async function freshPublications(uid: string, admin: boolean, accounts: Account[]) {
  const r = await repoOf(uid, admin);
  if (!r) return { pubs: await publicationsOf(uid), erreur: null as string | null };
  const { pubs, erreur } = await syncPublications(uid, admin, accounts, () => readPublications(r));
  return { pubs, erreur };
}

/** Versions publiées de l'appelant, de la plus récente à la plus ancienne (`versionsList`). 100 lectures par jour. */
export const listVersions = onCall({ secrets: [LEEKWARS_GITHUB_TOKEN, ACCOUNTS_KEY] }, async (req) => {
  const uid = await requireMember(req);
  await quota(uid, "listversions", 100, "Trop de lectures des versions aujourd'hui.");
  const accounts = await accountsOf(uid);
  const { pubs, erreur } = await freshPublications(uid, req.auth?.token.admin === true, accounts);
  return { versions: versionsList(pubs, accounts), publicationsErreur: erreur };
});

/** Version annoncée par `DEPLOYED.ts` sur un compte : arborescence, puis lecture du seul fichier de version. */
async function announced(farmerId: number): Promise<{ annonce: Announced | null; erreur: string | null }> {
  try {
    const path = remoteTree(await lwAuth(farmerId, "GET", "ai/get-farmer-tree")).files.find(isReleaseFile);
    if (!path) return { annonce: null, erreur: "DEPLOYED.ts absent du site." };
    const ai = await lwAuth(farmerId, "POST", "ai/read", { path });
    const annonce = parseDeployedVersion(ai?.code);
    return annonce ? { annonce, erreur: null } : { annonce: null, erreur: "DEPLOYED_VERSION illisible dans DEPLOYED.ts." };
  } catch (e: any) {
    console.error(`Contrôle du site : compte ${farmerId} illisible`, e?.message ?? e);
    return { annonce: null, erreur: toHttps(e).message };
  }
}

/**
 * Contrôle de conformité des comptes `farmerIds` de l'appelant (tous par défaut) : par compte, `etat` (`conforme`, `ecart`,
 * `illisible`), version annoncée par le site, version attendue (publication la plus récente), erreur éventuelle et
 * `deploiementEnCours` (un écart est alors normal). 30 contrôles par jour.
 */
export const checkOnline = onCall({ secrets: [LEEKWARS_GITHUB_TOKEN, ACCOUNTS_KEY], timeoutSeconds: 120 }, async (req) => {
  const uid = await requireMember(req);
  const accounts = await accountsOf(uid);
  const ids = parseAccounts(req.data?.farmerIds, accounts.map((a) => a.farmerId), MAX_ACCOUNTS);
  await quota(uid, "checkonline", 30, "Trop de contrôles du site aujourd'hui.");
  const { pubs, erreur: publicationsErreur } = await freshPublications(uid, req.auth?.token.admin === true, accounts);
  const online = latestByAccount(accounts, pubs);
  const comptes = [];
  // Un compte à la fois : au plus 2 requêtes Leek Wars chacun, au débit de lwSend.
  for (const a of accounts.filter((x) => ids.includes(x.farmerId))) {
    const p = online.get(a.farmerId);
    const attendu = p ? { numero: Number.isInteger(p.number) ? (p.number as number) : null, build: buildOf(p), commit: p.commit.slice(0, 7) } : null;
    const { annonce, erreur } = await announced(a.farmerId);
    comptes.push({
      farmerId: a.farmerId, name: a.name, etat: conformity(annonce, attendu), annonce, attendu, erreur,
      deploiementEnCours: (await deployingMessage(a.farmerId)) !== null,
    });
  }
  return { comptes, publicationsErreur };
});
