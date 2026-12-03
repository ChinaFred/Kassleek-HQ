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
