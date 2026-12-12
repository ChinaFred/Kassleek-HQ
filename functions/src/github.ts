import { onCall, HttpsError } from "firebase-functions/v2/https";
import { getFirestore, FieldValue } from "firebase-admin/firestore";
import { defineSecret } from "firebase-functions/params";
import { requireMember } from "./access";
import { ACCOUNTS_KEY, encrypt, decrypt } from "./crypto";
import { accountsOf, accountsOnline, deploymentsOf, syncPublications } from "./deployVersions";

/** Jeton GitHub du serveur, limité à ChinaFred/Leekwars-AIs : dépôt par défaut de l'administrateur. */
export const LEEKWARS_GITHUB_TOKEN = defineSecret("LEEKWARS_GITHUB_TOKEN");

/** Dépôt d'IA par défaut de l'administrateur, tant qu'il n'en choisit pas un autre. */
export const DEFAULT_REPO = "ChinaFred/Leekwars-AIs";
const WORKFLOW = "deploy-leek.yml";

/** Dépôt d'IA d'un utilisateur et le jeton qui l'ouvre. */
export type Repo = { name: string; token: string };

const aad = (uid: string) => `github:${uid}`;
const REPO_RE = /^[A-Za-z0-9_.-]{1,100}\/[A-Za-z0-9_.-]{1,100}$/;
// Jeton à grain fin seulement : un jeton classique (ghp_) ouvrirait tous les dépôts de l'utilisateur.
const TOKEN_RE = /^github_pat_[A-Za-z0-9_]{20,255}$/;
const enc = (v: string) => encodeURIComponent(v);
const encPath = (p: string) => p.split("/").map(enc).join("/");

/** Compte un appel de `uid` dans le plafond journalier `kind` (transaction, avant tout appel externe). */
export async function quota(uid: string, kind: string, cap: number, message: string) {
  const db = getFirestore();
  const ref = db.doc(`usage/${kind}-${uid}-${new Date().toISOString().slice(0, 10)}`);
  await db.runTransaction(async (t) => {
    const n = ((await t.get(ref)).get("calls") as number | undefined) ?? 0;
    if (n >= cap) throw new HttpsError("resource-exhausted", message);
    t.set(ref, { calls: n + 1, uid }, { merge: true });
  });
}

/**
 * Dépôt d'IA de l'appelant : celui qu'il a choisi (menu ⋮ › Mon dépôt d'IA), sinon, pour l'administrateur,
 * Leekwars-AIs avec le jeton du serveur. `null` : aucun dépôt.
 */
export async function repoOf(uid: string, admin: boolean): Promise<Repo | null> {
  const doc = (await getFirestore().doc(`userGithub/${uid}`).get()).data();
  if (doc?.repo && doc?.token) return { name: doc.repo, token: decrypt(doc.token, aad(uid)) };
  if (!admin) return null;
  const token = LEEKWARS_GITHUB_TOKEN.value();
  if (!token || token === "absent") return null;
  return { name: DEFAULT_REPO, token };
}

export async function requireRepo(uid: string, admin: boolean): Promise<Repo> {
  const r = await repoOf(uid, admin);
  if (!r) throw new HttpsError("failed-precondition", "Aucun dépôt d'IA : choisis le tien (menu ⋮ › Mon dépôt d'IA).");
  return r;
}

/** Appel à l'API GitHub sur `repos/{dépôt}{sub}`, avec le jeton de ce dépôt. */
export { enc, encPath };

/** Délai de chaque appel à l'API GitHub. */
const GH_TIMEOUT_MS = 20_000;

/** Corps d'une réponse lu jusqu'à `maxBytes` octets ; null au-delà (lecture arrêtée, rien de plus n'est gardé en mémoire). */
async function readCappedBytes(res: Response, maxBytes: number): Promise<Buffer | null> {
  if (Number(res.headers.get("content-length") ?? "") > maxBytes) {
    await res.body?.cancel().catch(() => undefined);
    return null;
  }
  const reader = res.body?.getReader();
  if (!reader) return Buffer.alloc(0);
  const chunks: Uint8Array[] = [];
  let size = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > maxBytes) {
      await reader.cancel().catch(() => undefined);
      return null;
    }
    chunks.push(value);
  }
  return Buffer.concat(chunks);
}

async function readCapped(res: Response, maxBytes: number): Promise<string | null> {
  return (await readCappedBytes(res, maxBytes))?.toString("utf8") ?? null;
}

/**
 * Fichier binaire du dépôt servi par une redirection (archive d'un artefact : 302 vers un stockage de GitHub). La
 * redirection est suivie à la main, sans le jeton ; le corps est refusé au-delà de `maxBytes` octets (`failed-precondition`).
 */
export async function ghDownload(r: Repo, sub: string, maxBytes: number): Promise<Buffer> {
  const get = async (url: string, auth: boolean) => {
    try {
      return await fetch(url, {
        redirect: "manual",
        headers: auth ? { Authorization: `Bearer ${r.token}`, Accept: "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28" } : {},
        signal: AbortSignal.timeout(GH_TIMEOUT_MS),
      });
    } catch (e: any) {
      console.error(`GitHub ${sub} : ${e?.name === "TimeoutError" ? `pas de réponse en ${GH_TIMEOUT_MS / 1000} s` : "requête impossible"}`, e?.name ?? "");
      throw new HttpsError("unavailable", "GitHub injoignable : réessaie plus tard.");
    }
  };
  let res = await get(`https://api.github.com/repos/${r.name}${sub}`, true);
  if (res.status >= 300 && res.status < 400) {
    const location = res.headers.get("location") ?? "";
    await res.body?.cancel().catch(() => undefined);
    if (!location.startsWith("https://")) throw new HttpsError("failed-precondition", "Redirection inattendue de GitHub.");
    res = await get(location, false);
  }
  if (!res.ok) {
    await res.body?.cancel().catch(() => undefined);
    console.error(`GitHub ${sub} : ${res.status}`);
    if (res.status === 401) throw new HttpsError("permission-denied", "Jeton GitHub refusé ou expiré : remplace-le (menu ⋮ › Mon dépôt d'IA).");
    throw new HttpsError(res.status === 403 || res.status === 404 || res.status === 410 ? "permission-denied" : "unavailable", `GitHub refuse (${res.status}).`);
  }
  const bytes = await readCappedBytes(res, maxBytes);
  if (bytes === null) {
    console.error(`GitHub ${sub} : fichier de plus de ${maxBytes} octets refusé`);
    throw new HttpsError("failed-precondition", `Fichier trop gros sur GitHub (${maxBytes} octets au plus).`);
  }
  return bytes;
}

/** Appel à l'API GitHub ; `maxBytes` : réponse JSON refusée au-delà de cette taille (`failed-precondition`). */
export async function gh<T = any>(r: Repo, sub: string, init: RequestInit = {}, maxBytes?: number): Promise<T> {
  let res: Response;
  try {
    res = await fetch(`https://api.github.com/repos/${r.name}${sub}`, {
      ...init,
      headers: { Authorization: `Bearer ${r.token}`, Accept: "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28", ...(init.headers ?? {}) },
      signal: AbortSignal.timeout(GH_TIMEOUT_MS),
    });
  } catch (e: any) {
    // Chemin seulement dans le journal : ni jeton ni en-tête.
    console.error(`GitHub ${sub} : ${e?.name === "TimeoutError" ? `pas de réponse en ${GH_TIMEOUT_MS / 1000} s` : "requête impossible"}`, e?.name ?? "");
    throw new HttpsError("unavailable", e?.name === "TimeoutError" ? "GitHub ne répond pas : réessaie plus tard." : "GitHub injoignable : réessaie plus tard.");
  }
  if (res.status === 204) return undefined as T;
  if (maxBytes !== undefined && res.ok) {
    const text = await readCapped(res, maxBytes);
    if (text === null) {
      console.error(`GitHub ${sub} : réponse de plus de ${maxBytes} octets refusée`);
      throw new HttpsError("failed-precondition", `Fichier trop gros sur GitHub (${maxBytes / 1_000_000} Mo au plus).`);
    }
    try {
      return JSON.parse(text) as T;
    } catch {
      throw new HttpsError("failed-precondition", "Réponse GitHub illisible (JSON attendu).");
    }
  }
  const body: any = await res.json().catch(() => null);
  if (!res.ok) {
    console.error(`GitHub ${sub} : ${res.status}`);
    const msg = String(body?.message ?? "erreur").slice(0, 200);
    if (res.status === 401) throw new HttpsError("permission-denied", "Jeton GitHub refusé ou expiré : remplace-le (menu ⋮ › Mon dépôt d'IA).");
    throw new HttpsError(res.status === 403 || res.status === 404 ? "permission-denied" : "unavailable", `GitHub refuse (${res.status}) : ${msg}`);
  }
  return body as T;
}

/**
 * Enregistre le dépôt d'IA de l'utilisateur et son jeton GitHub. Le jeton est vérifié (lecture du dépôt et du
 * workflow de déploiement), chiffré dans `userGithub/{uid}` (fermé à tout client) et jamais renvoyé ; `users/{uid}`
 * garde le nom du dépôt et les 4 derniers caractères du jeton. `repo` vide : retire le dépôt.
 */
export const setGithubRepo = onCall({ secrets: [ACCOUNTS_KEY] }, async (req) => {
  const uid = await requireMember(req);
  const repo = String(req.data?.repo ?? "").trim().replace(/^https:\/\/github\.com\//, "").replace(/\.git$/, "").replace(/\/$/, "");
  const token = String(req.data?.token ?? "").trim();
  const db = getFirestore();
  if (!repo) {
    const batch = db.batch();
    batch.delete(db.doc(`userGithub/${uid}`));
    batch.set(db.doc(`users/${uid}`), { githubRepo: null, githubTokenHint: null, githubAt: FieldValue.serverTimestamp() }, { merge: true });
    await batch.commit();
    return { repo: null };
  }
  if (!REPO_RE.test(repo) || repo.split("/").some((p) => p === "." || p === "..")) throw new HttpsError("invalid-argument", "Dépôt attendu sous la forme propriétaire/nom.");
  if (!TOKEN_RE.test(token)) throw new HttpsError("invalid-argument", "Ce n'est pas un jeton GitHub à grain fin (github_pat_…) : voir l'aide.");
  // 10 essais par jour : la Function ne doit pas servir à tester des jetons en masse.
  await quota(uid, "setgithub", 10, "Trop d'essais de jeton aujourd'hui.");
  const r: Repo = { name: repo, token };
  const info = await gh(r, "");
  // Mode hq : HQ écrit lui-même les IA, le workflow n'est pas exigé (jeton en lecture seule).
  const hq = (await db.doc(`users/${uid}`).get()).get("deployMode") === "hq";
  if (!hq) try {
    await gh(r, `/actions/workflows/${WORKFLOW}`);
  } catch (e) {
    if (e instanceof HttpsError && e.code === "permission-denied") {
      throw new HttpsError("failed-precondition", `Le jeton ouvre ${info.full_name}, mais pas son workflow ${WORKFLOW} : vérifie qu'il existe et que le jeton a la permission Actions (voir l'aide).`);
    }
    throw e;
  }
  const name = String(info.full_name ?? repo);
  const hint = `…${token.slice(-4)}`;
  const batch = db.batch();
  batch.set(db.doc(`userGithub/${uid}`), { repo: name, token: encrypt(token, aad(uid)), updatedAt: FieldValue.serverTimestamp() });
  batch.set(db.doc(`users/${uid}`), { githubRepo: name, githubTokenHint: hint, githubAt: FieldValue.serverTimestamp() }, { merge: true });
  await batch.commit();
  return { repo: name, hint };
});

const subject = (msg: string) => msg.split("\n")[0];
export const strategy = (msg: string) => msg.split("\n").find((l) => l.startsWith("Version:"))?.slice(8).trim() ?? null;

/** Historique des publications du dépôt d'IA : `data/` depuis le retrait de Garden, `LWGarden/Data/` avant. */
const PUBLICATIONS = ["data/publications.json", "LWGarden/Data/publications.json"];

/** Taille maximale lue de l'historique des publications (le fichier vient du dépôt d'IA : non fiable). */
export const MAX_PUBLICATIONS_BYTES = 10_000_000;

/**
 * Contenu brut de l'historique des publications (premier emplacement trouvé). On ne passe à l'emplacement suivant que sur un
 * 404 : un fichier trop gros ou un refus n'est pas pris pour « fichier absent ». Lève une erreur si aucun n'est lisible.
 */
export async function readPublications(r: Repo, ref?: string): Promise<unknown> {
  let last: unknown;
  for (const path of PUBLICATIONS) {
    try {
      return await gh<unknown>(r, `/contents/${encPath(path)}${ref ? `?ref=${enc(ref)}` : ""}`, {
        headers: { Accept: "application/vnd.github.raw+json" },
      }, MAX_PUBLICATIONS_BYTES);
    } catch (e: any) {
      last = e;
      if (!/\(404\)/.test(String(e?.message ?? ""))) throw e;
    }
  }
  throw last;
}

/** Publication de Garden : commit court publié, numéro lisible et date de publication (secondes). */
type Pub = { commit: string; number: number; build: number; at: number; text: string };

/**
 * Publications numérotées (« version N », depuis le 3 décembre 2026) lues dans l'historique du dépôt d'IA, de la plus
 * ancienne à la plus récente. Vide si le fichier est absent ou illisible : les versions restent affichées par leur commit.
 */
async function publications(r: Repo, ref: string): Promise<Pub[]> {
  try {
    const raw = await readPublications(r, ref);
    if (!Array.isArray(raw)) return [];
    return raw.slice(-1000)
      .filter((p) => typeof p?.commit === "string" && /^[0-9a-f]{7,40}$/.test(p.commit) && Number.isSafeInteger(p?.number) && p.number > 0)
      .map((p) => ({
        commit: p.commit.slice(0, 7), number: p.number, at: Number(p.published_at) || 0,
        build: Number.isSafeInteger(p.build) && p.build > 0 && p.build <= 100_000 ? p.build : 0,
        // Texte de la release : ligne « Version: » du commit publié, sinon son sujet (300 caractères au plus).
        text: String((typeof p.message === "string" ? strategy(p.message) : null) ?? p.subject ?? "").slice(0, 300),
      }))
      .sort((a, b) => a.at - b.at);
  } catch {
    return [];
  }
}

/**
 * Numéro de version d'un commit : sa publication s'il en a une ; sinon, si `at` (secondes) est donné, la dernière
 * publication faite avant : un déploiement sans changement du code des IA garde le numéro de la version en place.
 */
export function pubOf(pubs: Pub[], sha: string | null | undefined, at?: number): Pub | null {
  if (!sha) return null;
  const exact = pubs.filter((p) => p.commit === sha.slice(0, 7)).pop();
  if (exact) return exact;
  if (at == null) return null;
  return pubs.filter((p) => p.at <= at).pop() ?? null;
}

export const versionOf = (pubs: Pub[], sha: string | null | undefined, at?: number) => pubOf(pubs, sha, at)?.number ?? null;

/**
 * Ce qui est déployé, ce qui attend sur la branche par défaut, et les derniers déploiements. `comptes` : source unique de ce
 * qui est en ligne sur chaque compte, quel que soit le mode (publication la plus récente toutes origines, relue dans
 * `publications.json` à chaque appel ; état du dernier déploiement par HQ du compte s'il n'a pas fini `ok`).
 */
export const deployStatus = onCall({ secrets: [LEEKWARS_GITHUB_TOKEN, ACCOUNTS_KEY] }, async (req) => {
  const uid = await requireMember(req);
  await quota(uid, "deploystatus", 200, "Trop de consultations du déploiement aujourd'hui.");
  const admin = req.auth?.token.admin === true;
  const r = await requireRepo(uid, admin);
  const accounts = await accountsOf(uid);
  const [{ pubs: published, erreur: publicationsErreur }, deployments] = await Promise.all([
    syncPublications(uid, admin, accounts, () => readPublications(r)), deploymentsOf(uid),
  ]);
  const comptes = accountsOnline(accounts, published, deployments, r.name);
  const repo = await gh(r, "");
  const branch = repo.default_branch as string;
  const head = await gh(r, `/commits/${enc(branch)}`);
  // Mode hq : le dernier déploiement réussi par HQ tient lieu de tag leek-* (le workflow n'est pas lancé, ni lu).
  const hq = (await getFirestore().doc(`users/${uid}`).get()).get("deployMode") === "hq";
  let base: { ref: string; tag: string | null; number?: number | null; build?: number; release?: string | null } | null = null;
  if (hq) {
    // Deux égalités, sans orderBy : aucune dépendance à un index composite ; le plus récent est choisi ici.
    const oks = await getFirestore().collection("deployments").where("ownerUid", "==", uid).where("etat", "==", "ok").get();
    const at = (d: FirebaseFirestore.QueryDocumentSnapshot) => d.get("createdAt")?.toMillis?.() ?? 0;
    const last = oks.docs.sort((a, b) => at(b) - at(a))[0];
    if (last) {
      const b = last.get("build");
      base = {
        ref: String(last.get("commit")), tag: null, number: last.get("numero") ?? null, build: Number.isSafeInteger(b) && b > 0 ? b : 0,
        release: last.get("titre") ?? null,
      };
    }
  } else {
    const refs = await gh<any[]>(r, "/git/matching-refs/tags/leek-");
    const lastTag = refs.map((r) => r.ref.replace("refs/tags/", "")).sort().pop() ?? null;
    if (lastTag) base = { ref: lastTag, tag: lastTag };
  }
  let deployed: any = null;
  let pending: any[] = [];
  let srcChanged = false;
  if (base) {
    const cmp = await gh(r, `/compare/${enc(base.ref)}...${enc(branch)}`);
    deployed = { tag: base.tag, sha: cmp.merge_base_commit?.sha ?? null };
    // Le code des IA a-t-il changé depuis le dernier déploiement ? (les commits de données du bot ne comptent pas)
    srcChanged = (cmp.files ?? []).some((f: any) => f.filename.startsWith("src/"));
    pending = (cmp.commits ?? []).filter((c: any) => c.parents?.length < 2 && !c.commit.message.startsWith("chore(data)")).reverse().slice(0, 30).map((c: any) => ({
      sha: c.sha.slice(0, 7), subject: subject(c.commit.message), version: strategy(c.commit.message), date: c.commit.committer?.date,
    }));
  }
  const runs = hq ? { workflow_runs: [] } : await gh(r, `/actions/workflows/${WORKFLOW}/runs?per_page=5`);
  const pubs = hq ? [] : await publications(r, branch);
  const now = Date.now() / 1000;
  const secs = (iso: string | null | undefined) => (iso ? Date.parse(iso) / 1000 : undefined);
  if (deployed && hq) {
    deployed.number = base?.number ?? null;
    deployed.build = base?.build ?? 0;
    deployed.release = base?.release ?? null;
  } else if (deployed) {
    const p = pubOf(pubs, deployed.sha, now);
    deployed.number = p?.number ?? null;
    deployed.build = p?.build ?? 0;
    deployed.release = p?.text ?? null;
  }
  const headPub = hq ? null : pubOf(pubs, head.sha, srcChanged ? undefined : now);
  const headNumber = hq ? (srcChanged ? null : deployed?.number ?? null) : headPub?.number ?? null;
  const headBuild = hq ? (srcChanged ? 0 : deployed?.build ?? 0) : headPub?.build ?? 0;
  return {
    repo: r.name,
    branch,
    mode: hq ? "hq" : "workflow",
    head: {
      sha: head.sha.slice(0, 7), commit: head.sha, number: headNumber, build: headBuild, subject: subject(head.commit.message), version: strategy(head.commit.message),
      date: head.commit.committer?.date,
    },
    deployed,
    comptes,
    publicationsErreur,
    pending,
    srcChanged,
    runs: runs.workflow_runs.map((r: any) => ({
      id: r.id, status: r.status, conclusion: r.conclusion, createdAt: r.created_at, url: r.html_url, sha: r.head_sha.slice(0, 7),
      // Un run terminé a la version publiée à sa fin (la sienne, ou celle en place si le code des IA n'a pas changé).
      ...(() => {
        const p = pubOf(pubs, r.head_sha, r.status === "completed" && r.conclusion === "success" ? secs(r.updated_at) : undefined);
        return { number: p?.number ?? null, build: p?.build ?? 0, release: p?.text ?? null };
      })(),
      event: r.event,
    })),
  };
});

/** Lance le déploiement des IA (workflow du dépôt d'IA de l'appelant). Jamais de suppression d'IA. */
export const deployAIs = onCall({ secrets: [LEEKWARS_GITHUB_TOKEN, ACCOUNTS_KEY] }, async (req) => {
  const uid = await requireMember(req);
  // Un seul chemin actif (ADR-003) : en mode hq, le déploiement passe par startDeploy.
  if ((await getFirestore().doc(`users/${uid}`).get()).get("deployMode") === "hq") {
    throw new HttpsError("failed-precondition", "Ton mode de déploiement est « HQ » : utilise « Déployer avec HQ ».");
  }
  await quota(uid, "deploy", 10, "Plafond de 10 déploiements par jour atteint.");
  const r = await requireRepo(uid, req.auth?.token.admin === true);
  const runs = await gh(r, `/actions/workflows/${WORKFLOW}/runs?per_page=5`);
  if (runs.workflow_runs.some((r: any) => r.status !== "completed")) {
    throw new HttpsError("failed-precondition", "Un déploiement est déjà en cours : attends sa fin.");
  }
  const repo = await gh(r, "");
  await gh(r, `/actions/workflows/${WORKFLOW}/dispatches`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ ref: repo.default_branch, inputs: { supprimer: false } }),
  });
  return { ok: true };
});

const TEST_AI_FILE = /^[A-Za-z0-9_-]{1,60}\.ts$/;

/** Première phrase du premier commentaire de documentation d'un fichier (description d'une IA de test), 200 caractères au plus. */
export function firstDocSentence(src: string): string {
  const m = /\/\*\*([\s\S]*?)\*\//.exec(src);
  if (!m) return "";
  const text = m[1].split("\n").map((l) => l.replace(/^\s*\*\s?/, "").trim()).join(" ").replace(/\s+/g, " ").trim();
  return (/^.*?[.!?](\s|$)/.exec(text)?.[0] ?? text).trim().slice(0, 200);
}

/**
 * IA de test du dépôt d'IA de l'appelant (`src/Tests/*.ts`, 20 au plus) : chemin sur le site (`Tests/<fichier>`), nom
 * affiché et phrase de description (premier commentaire du fichier). Liste vide si le dossier n'existe pas.
 */
export const testAis = onCall({ secrets: [LEEKWARS_GITHUB_TOKEN, ACCOUNTS_KEY] }, async (req) => {
  const uid = await requireMember(req);
  await quota(uid, "testais", 100, "Trop de lectures des IA de test aujourd'hui.");
  const r = await requireRepo(uid, req.auth?.token.admin === true);
  let list: unknown;
  try {
    list = await gh<unknown>(r, "/contents/src/Tests");
  } catch {
    return { ais: [] };
  }
  const files = (Array.isArray(list) ? list : [])
    .filter((f: any) => f?.type === "file" && typeof f?.name === "string" && TEST_AI_FILE.test(f.name))
    .slice(0, 20);
  // Lectures en parallèle : 20 fichiers au plus, une description manquante n'empêche pas les autres.
  const ais = await Promise.all((files as any[]).map(async (f) => {
    let doc = "";
    try {
      const c = await gh<any>(r, `/contents/src/Tests/${enc(f.name)}`);
      if (c?.encoding === "base64" && typeof c.content === "string") doc = firstDocSentence(Buffer.from(c.content, "base64").toString("utf8"));
    } catch {
      // Sans description : l'IA reste proposée par son nom.
    }
    const name = f.name.replace(/\.ts$/, "").replace(/^Test_/, "").replace(/_/g, " ");
    return { path: `Tests/${f.name}`, name, doc };
  }));
  return { ais };
});
