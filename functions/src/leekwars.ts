// Lecture de l'API publique Leek Wars (sans authentification).
const BASE = "https://leekwars.com/api";
// Espacement entre deux requêtes de l'instance. Leek Wars refuse au-delà de 5 requêtes par seconde (`rate_limit`), et
// plusieurs instances (synchro, relevé des combats, passage planifié) partagent ce plafond : 3 par seconde chacune au plus.
const DELAY_MS = 350;
/** Nouveaux essais après un refus `rate_limit` (HTTP 429, requête non jouée). */
const RATE_RETRIES = 3;

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

// File d'attente : chaque requête prend son tour après la précédente, même lancées ensemble (`Promise.all`).
let queue: Promise<void> = Promise.resolve();
let last = 0;

function slot(): Promise<void> {
  const turn = queue.then(async () => {
    const wait = last + DELAY_MS - Date.now();
    if (wait > 0) await sleep(wait);
    last = Date.now();
  });
  queue = turn;
  return turn;
}

/** Attente avant l'essai `attempt` (1, 2, 3) après un 429 : `retry_after` de Leek Wars (secondes) ou 1 s, doublée à chaque essai, 8 s au plus. */
export function rateWait(attempt: number, retryAfter: unknown): number {
  const base = typeof retryAfter === "number" && retryAfter > 0 ? retryAfter * 1000 : 1000;
  return Math.min(8000, base * 2 ** (attempt - 1)) + 250;
}

/** Envoie la requête ; sur un refus de débit (429), attend puis la rejoue, `RATE_RETRIES` fois au plus. */
async function paced(send: () => Promise<Response>): Promise<Response> {
  for (let attempt = 1; ; attempt++) {
    await slot();
    const res = await send();
    if (res.status !== 429 || attempt > RATE_RETRIES) return res;
    const body: any = await res.json().catch(() => null);
    await sleep(rateWait(attempt, body?.retry_after));
  }
}

export async function lwGet<T = any>(path: string): Promise<T> {
  const res = await paced(() => fetch(`${BASE}/${path}`, { signal: AbortSignal.timeout(SEND_TIMEOUT_MS) }));
  if (res.status === 429) throw new Error("Leek Wars limite le nombre de requêtes : réessaie dans une minute.");
  if (!res.ok) throw new Error(`Leek Wars ${path} : HTTP ${res.status}`);
  return (await res.json()) as T;
}

/** Connexion par identifiant et mot de passe. Renvoie le fermier, ou null si Leek Wars refuse. */
export async function lwLogin(login: string, password: string): Promise<{ farmer: any; token: string } | null> {
  await slot();
  const res = await fetch(`${BASE}/farmer/login-token`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ login, password }),
    signal: AbortSignal.timeout(SEND_TIMEOUT_MS),
  });
  // 429 (trop de requêtes) et 5xx : panne passagère, pas un refus des identifiants.
  if (res.status >= 500 || res.status === 429) throw new Error(`Leek Wars indisponible : HTTP ${res.status}`);
  const body: any = await res.json().catch(() => null);
  if (!res.ok || typeof body?.token !== "string" || !body?.farmer?.id) return null;
  return { farmer: body.farmer, token: body.token };
}

/** Délai de chaque requête authentifiée. */
const SEND_TIMEOUT_MS = 20_000;

/** Requête authentifiée brute (Bearer). Paramètres en JSON dans le corps, y compris pour DELETE. */
export async function lwSend(method: string, path: string, token: string, body?: object): Promise<Response> {
  try {
    return await paced(() => fetch(`${BASE}/${path}`, {
      method,
      headers: { Authorization: `Bearer ${token}`, ...(body ? { "Content-Type": "application/json" } : {}) },
      body: body ? JSON.stringify(body) : undefined,
      signal: AbortSignal.timeout(SEND_TIMEOUT_MS),
    }));
  } catch (e: any) {
    // Chemin seulement dans le journal : ni jeton ni corps (qui peut porter un code d'IA).
    const timeout = e?.name === "TimeoutError";
    console.error(`Leek Wars ${method} ${path} : ${timeout ? `pas de réponse en ${SEND_TIMEOUT_MS / 1000} s` : "requête impossible"}`, e?.name ?? "");
    throw new Error(timeout ? `Leek Wars ne répond pas (${path}) : réessaie plus tard.` : `Leek Wars injoignable (${path}).`);
  }
}
