// Lecture de l'API publique Leek Wars (sans authentification).
const BASE = "https://leekwars.com/api";
const DELAY_MS = 250; // espacement entre deux requêtes, pour ne pas charger le site

let last = 0;

async function slot() {
  const wait = last + DELAY_MS - Date.now();
  if (wait > 0) await new Promise((r) => setTimeout(r, wait));
  last = Date.now();
}

export async function lwGet<T = any>(path: string): Promise<T> {
  await slot();
  const res = await fetch(`${BASE}/${path}`, { signal: AbortSignal.timeout(SEND_TIMEOUT_MS) });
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
  await slot();
  try {
    return await fetch(`${BASE}/${path}`, {
      method,
      headers: { Authorization: `Bearer ${token}`, ...(body ? { "Content-Type": "application/json" } : {}) },
      body: body ? JSON.stringify(body) : undefined,
      signal: AbortSignal.timeout(SEND_TIMEOUT_MS),
    });
  } catch (e: any) {
    // Chemin seulement dans le journal : ni jeton ni corps (qui peut porter un code d'IA).
    const timeout = e?.name === "TimeoutError";
    console.error(`Leek Wars ${method} ${path} : ${timeout ? `pas de réponse en ${SEND_TIMEOUT_MS / 1000} s` : "requête impossible"}`, e?.name ?? "");
    throw new Error(timeout ? `Leek Wars ne répond pas (${path}) : réessaie plus tard.` : `Leek Wars injoignable (${path}).`);
  }
}
