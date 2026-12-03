// Lecture de l'API publique Leek Wars (sans authentification).
const BASE = "https://leekwars.com/api";
const DELAY_MS = 250; // espacement entre deux requêtes, pour ne pas charger le site

let last = 0;

export async function lwGet<T = any>(path: string): Promise<T> {
  const wait = last + DELAY_MS - Date.now();
  if (wait > 0) await new Promise((r) => setTimeout(r, wait));
  last = Date.now();
  const res = await fetch(`${BASE}/${path}`);
  if (!res.ok) throw new Error(`Leek Wars ${path} : HTTP ${res.status}`);
  return (await res.json()) as T;
}

/** Connexion par identifiant et mot de passe. Renvoie le fermier, ou null si Leek Wars refuse. */
export async function lwLogin(login: string, password: string): Promise<{ farmer: any; token: string } | null> {
  const wait = last + DELAY_MS - Date.now();
  if (wait > 0) await new Promise((r) => setTimeout(r, wait));
  last = Date.now();
  const res = await fetch(`${BASE}/farmer/login-token`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ login, password }),
  });
  if (res.status >= 500) throw new Error(`Leek Wars indisponible : HTTP ${res.status}`);
  const body: any = await res.json().catch(() => null);
  if (!res.ok || typeof body?.token !== "string" || !body?.farmer?.id) return null;
  return { farmer: body.farmer, token: body.token };
}
