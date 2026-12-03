import { createCipheriv, createDecipheriv, randomBytes } from "node:crypto";
import { defineSecret } from "firebase-functions/params";

/** Clé AES-256 (base64, 32 octets) dans Secret Manager, créée par le workflow de déploiement. */
export const ACCOUNTS_KEY = defineSecret("ACCOUNTS_KEY");

function key(): Buffer {
  const k = Buffer.from(ACCOUNTS_KEY.value(), "base64");
  if (k.length !== 32) throw new Error("ACCOUNTS_KEY doit faire 32 octets.");
  return k;
}

/** Chiffre un texte (AES-256-GCM). Résultat : iv.tag.données, en base64. */
/** `aad` lie le chiffré à son document (ex. l'id du fermier) : un chiffré déplacé ailleurs ne se déchiffre pas. */
export function encrypt(plain: string, aad: string): string {
  const iv = randomBytes(12);
  const c = createCipheriv("aes-256-gcm", key(), iv, { authTagLength: 16 });
  c.setAAD(Buffer.from(aad, "utf8"));
  const data = Buffer.concat([c.update(plain, "utf8"), c.final()]);
  return [iv, c.getAuthTag(), data].map((b) => b.toString("base64")).join(".");
}

export function decrypt(payload: string, aad: string): string {
  const parts = payload.split(".");
  if (parts.length !== 3) throw new Error("Chiffré mal formé.");
  const [iv, tag, data] = parts.map((p) => Buffer.from(p, "base64"));
  if (iv.length !== 12 || tag.length !== 16) throw new Error("Chiffré mal formé.");
  const d = createDecipheriv("aes-256-gcm", key(), iv, { authTagLength: 16 });
  d.setAAD(Buffer.from(aad, "utf8"));
  d.setAuthTag(tag);
  return Buffer.concat([d.update(data), d.final()]).toString("utf8");
}
