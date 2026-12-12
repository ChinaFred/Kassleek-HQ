import { getFirestore } from "firebase-admin/firestore";
import { decrypt } from "./crypto";
import { lwLogin, lwSend } from "./leekwars";

// Jetons de session Leek Wars, gardés en mémoire de l'instance (jamais stockés). Renouvelés après 30 min ou sur 401.
const TTL_MS = 30 * 60 * 1000;
const tokens = new Map<number, { token: string; until: number }>();

export class NoCredentials extends Error {}
/** Leek Wars refuse le mot de passe enregistré du compte. */
export class CredentialsRefused extends Error {}

async function login(farmerId: number): Promise<string> {
  const db = getFirestore();
  const [acc, secret] = await Promise.all([db.doc(`accounts/${farmerId}`).get(), db.doc(`accountSecrets/${farmerId}`).get()]);
  const login = acc.get("login");
  const cipher = secret.get("password");
  if (!login || !cipher) throw new NoCredentials(`Compte ${farmerId} sans identifiants : ajoute-le à nouveau avec son mot de passe.`);
  const session = await lwLogin(login, decrypt(cipher, `account:${farmerId}`));
  if (!session) throw new CredentialsRefused(`Leek Wars refuse les identifiants du compte ${acc.get("name") ?? farmerId} : mets à jour son mot de passe.`);
  tokens.set(farmerId, { token: session.token, until: Date.now() + TTL_MS });
  return session.token;
}

/**
 * Appel authentifié pour le compte `farmerId`. Reconnexion une fois si le jeton est refusé, sauf `relogin: false` (appel
 * dont le refus ne vient pas du jeton, comme un journal de combat illisible).
 */
export async function lwAuth<T = any>(farmerId: number, method: "GET" | "POST" | "DELETE", path: string, body?: object, opts: { relogin?: boolean } = {}): Promise<T> {
  const cached = tokens.get(farmerId);
  let token = cached && cached.until > Date.now() ? cached.token : await login(farmerId);
  let res = await lwSend(method, path, token, body);
  if (res.status === 401 && opts.relogin !== false) {
    token = await login(farmerId);
    res = await lwSend(method, path, token, body);
  }
  const payload: any = await res.json().catch(() => null);
  if (!res.ok) throw new LwError(res.status, lwErrorCode(res.status, payload));
  return payload as T;
}

/**
 * Code d'erreur d'une réponse refusée. Leek Wars répond `{error: code}`, mais `garden/start-*-fight` répond le code en
 * chaîne JSON nue (`"error_fight_target_not_in_garden"`) ; corps vide ou illisible : `HTTP <statut>`.
 */
export function lwErrorCode(status: number, payload: unknown): string {
  if (typeof payload === "string" && payload) return payload;
  const code = (payload as any)?.error;
  return typeof code === "string" && code ? code : `HTTP ${status}`;
}

export class LwError extends Error {
  constructor(public status: number, public code: string) {
    super(`Leek Wars : ${code}`);
  }
}
