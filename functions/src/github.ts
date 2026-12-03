import { onCall, HttpsError } from "firebase-functions/v2/https";
import { defineSecret } from "firebase-functions/params";

/** Jeton GitHub fine-grained limité à ChinaFred/Leekwars-AIs (Actions lecture/écriture, Contents lecture, Issues). */
export const LEEKWARS_GITHUB_TOKEN = defineSecret("LEEKWARS_GITHUB_TOKEN");

const REPO = "ChinaFred/Leekwars-AIs";
const WORKFLOW = "deploy-leek.yml";

async function gh<T = any>(path: string, init: RequestInit = {}): Promise<T> {
  const token = LEEKWARS_GITHUB_TOKEN.value();
  if (!token || token === "absent") {
    throw new HttpsError("failed-precondition", "Jeton GitHub absent : ajoute le secret LEEKWARS_GITHUB_TOKEN dans Kassleek-HQ (voir l'ADR).");
  }
  const res = await fetch(`https://api.github.com/${path}`, {
    ...init,
    headers: { Authorization: `Bearer ${token}`, Accept: "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28", ...(init.headers ?? {}) },
  });
  if (res.status === 204) return undefined as T;
  const body: any = await res.json().catch(() => null);
  if (!res.ok) {
    console.error(`GitHub ${path} : ${res.status}`, body?.message);
    throw new HttpsError(res.status === 401 || res.status === 403 ? "permission-denied" : "unavailable", `GitHub refuse (${res.status}) : ${body?.message ?? "erreur"}`);
  }
  return body as T;
}

function requireAdmin(req: any) {
  if (req.auth?.token.admin !== true) throw new HttpsError("permission-denied", "Réservé à l'administrateur.");
}

const subject = (msg: string) => msg.split("\n")[0];
const strategy = (msg: string) => msg.split("\n").find((l) => l.startsWith("Version:"))?.slice(8).trim() ?? null;

/** Ce qui est déployé, ce qui attend sur la branche par défaut, et les derniers déploiements. */
export const deployStatus = onCall({ secrets: [LEEKWARS_GITHUB_TOKEN] }, async (req) => {
  requireAdmin(req);
  const repo = await gh(`repos/${REPO}`);
  const branch = repo.default_branch as string;
  const head = await gh(`repos/${REPO}/commits/${branch}`);
  const refs = await gh<any[]>(`repos/${REPO}/git/matching-refs/tags/leek-`);
  const lastTag = refs.map((r) => r.ref.replace("refs/tags/", "")).sort().pop() ?? null;
  let deployed: any = null;
  let pending: any[] = [];
  let srcChanged = false;
  if (lastTag) {
    const cmp = await gh(`repos/${REPO}/compare/${lastTag}...${branch}`);
    deployed = { tag: lastTag, sha: cmp.merge_base_commit?.sha ?? null };
    // Le code des IA a-t-il changé depuis le dernier déploiement ? (les commits de données du bot ne comptent pas)
    srcChanged = (cmp.files ?? []).some((f: any) => f.filename.startsWith("src/"));
    pending = (cmp.commits ?? []).filter((c: any) => c.parents?.length < 2 && !c.commit.message.startsWith("chore(data)")).reverse().slice(0, 30).map((c: any) => ({
      sha: c.sha.slice(0, 7), subject: subject(c.commit.message), version: strategy(c.commit.message), date: c.commit.committer?.date,
    }));
  }
  const runs = await gh(`repos/${REPO}/actions/workflows/${WORKFLOW}/runs?per_page=5`);
  return {
    branch,
    head: { sha: head.sha.slice(0, 7), subject: subject(head.commit.message), version: strategy(head.commit.message), date: head.commit.committer?.date },
    deployed,
    pending,
    srcChanged,
    runs: runs.workflow_runs.map((r: any) => ({
      id: r.id, status: r.status, conclusion: r.conclusion, createdAt: r.created_at, url: r.html_url, sha: r.head_sha.slice(0, 7), event: r.event,
    })),
  };
});

/** Lance le déploiement des IA sur tous les comptes (workflow de Leekwars-AIs). Jamais de suppression d'IA. */
export const deployAIs = onCall({ secrets: [LEEKWARS_GITHUB_TOKEN] }, async (req) => {
  requireAdmin(req);
  const runs = await gh(`repos/${REPO}/actions/workflows/${WORKFLOW}/runs?per_page=5`);
  if (runs.workflow_runs.some((r: any) => r.status !== "completed")) {
    throw new HttpsError("failed-precondition", "Un déploiement est déjà en cours : attends sa fin.");
  }
  const repo = await gh(`repos/${REPO}`);
  await gh(`repos/${REPO}/actions/workflows/${WORKFLOW}/dispatches`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ ref: repo.default_branch, inputs: { supprimer: false } }),
  });
  return { ok: true };
});
