import { onRequest } from "firebase-functions/v2/https";

/** Chemin accepté : dossiers éventuels et nom en minuscules, chiffres et `_`, sous `/lwimg/`. Rien d'autre n'est relayé. */
const PATH = /^\/lwimg\/((?:[a-z0-9_]+\/){0,3}[a-z0-9_]+\.png)$/;

/**
 * Relais des images de leekwars.com, servi par Hosting sous `/lwimg/…`. Leek Wars n'envoie pas d'en-tête CORS :
 * sans relais, l'app web affiche ces images en éléments HTML posés au-dessus du canvas, qui passent devant les
 * fenêtres. Le CDN de Hosting garde chaque image un mois : la fonction n'est appelée qu'au premier affichage.
 * Images publiques, aucune donnée d'utilisateur : pas de contrôle d'accès.
 */
export const lwImage = onRequest({ invoker: "public", maxInstances: 5, memory: "256MiB" }, async (req, res) => {
  const m = PATH.exec(req.path);
  if (req.method !== "GET" || !m) {
    res.status(404).send("Not found");
    return;
  }
  try {
    const r = await fetch(`https://leekwars.com/image/${m[1]}`, { signal: AbortSignal.timeout(10_000) });
    const type = r.headers.get("content-type") ?? "";
    if (!r.ok || !type.startsWith("image/")) {
      // Pas de cache sur un échec : un refus passager de Leek Wars ne doit pas masquer l'image pendant une heure.
      res.set("Cache-Control", "no-store").status(404).send("Not found");
      return;
    }
    const body = Buffer.from(await r.arrayBuffer());
    if (body.length > 1_000_000) {
      res.status(413).send("Too large");
      return;
    }
    res.set("Content-Type", type).set("Cache-Control", "public, max-age=604800, s-maxage=2592000").send(body);
  } catch (e) {
    console.error("Relais d'image échoué", m[1], e);
    res.set("Cache-Control", "no-store").status(502).send("Bad gateway");
  }
});

/** Extensions relayées pour le lecteur de combat : type envoyé, types acceptés de Leek Wars, signature, taille maximale. */
const ASSETS: Record<string, { type: string; accept: string[]; magic: (b: Buffer) => boolean; max: number }> = {
  png: { type: "image/png", accept: ["image/png"], magic: (b) => b.subarray(0, 4).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47])), max: 2_000_000 },
  jpg: { type: "image/jpeg", accept: ["image/jpeg"], magic: (b) => b[0] === 0xff && b[1] === 0xd8, max: 2_000_000 },
  jpeg: { type: "image/jpeg", accept: ["image/jpeg"], magic: (b) => b[0] === 0xff && b[1] === 0xd8, max: 2_000_000 },
  webp: { type: "image/webp", accept: ["image/webp"], magic: (b) => b.toString("latin1", 0, 4) === "RIFF" && b.toString("latin1", 8, 12) === "WEBP", max: 2_000_000 },
  gif: { type: "image/gif", accept: ["image/gif"], magic: (b) => b.toString("latin1", 0, 4) === "GIF8", max: 2_000_000 },
  // Un SVG est du texte : il doit commencer par un prologue XML ou une balise <svg> (une page HTML d'erreur est refusée).
  svg: { type: "image/svg+xml", accept: ["image/svg+xml"], magic: (b) => /^(﻿)?\s*(<\?xml|<svg)/.test(b.toString("utf8", 0, 200)), max: 1_000_000 },
  mp3: { type: "audio/mpeg", accept: ["audio/mpeg", "audio/mp3"], magic: (b) => b.toString("latin1", 0, 3) === "ID3" || (b[0] === 0xff && (b[1] & 0xe0) === 0xe0), max: 5_000_000 },
  ogg: { type: "audio/ogg", accept: ["audio/ogg", "application/ogg"], magic: (b) => b.toString("latin1", 0, 4) === "OggS", max: 5_000_000 },
  wav: { type: "audio/wav", accept: ["audio/wav", "audio/x-wav", "audio/wave", "audio/vnd.wave"], magic: (b) => b.toString("latin1", 0, 4) === "RIFF" && b.toString("latin1", 8, 12) === "WAVE", max: 5_000_000 },
};

/**
 * Chemin accepté par le relais du lecteur : `/image/…` ou `/sound/…`, au plus quatre dossiers, segments faits de lettres,
 * chiffres, `_` et `-` (ni point, ni `..`, ni `/` en tête de segment, ni hôte), une extension de la liste fermée.
 * Les corps de poireaux (`/image/leek/svg/leek_11_front_green_angry.svg`) sont générés par Leek Wars : même forme.
 * Pas de chaîne de requête : le relais reçoit l'URL complète. Le client en ajoute pourtant à ses images (`VERSION_QUERY`) :
 * elles sont redirigées vers le même chemin sans elle (`assetRedirect`), jamais relayées telles quelles.
 */
const ASSET_PATH = /^\/(image|sound)\/((?:[A-Za-z0-9_][A-Za-z0-9_-]{0,63}\/){0,4}[A-Za-z0-9_][A-Za-z0-9_-]{0,127})\.([a-z0-9]{2,4})$/;

/**
 * Avatar d'éleveur, `/avatar/<id de l'éleveur>.png` (le client y ajoute `?<avatar_changed>`, redirigé comme les images).
 * Fichier envoyé par un joueur : seul un PNG est relayé (type forcé, signature vérifiée, CSP `sandbox`), jamais un SVG.
 */
const AVATAR_PATH = /^\/avatar\/([1-9][0-9]{0,9})\.png$/;

/**
 * Chaîne de requête d'une URL du relais. Le client officiel en ajoute à ses images (commit épinglé) : `?0` à toute texture
 * du jeu (`Texture`, `player/game/texture.ts`), `?2` aux chapeaux et drapeaux, donc `?2?0` pour un chapeau, et
 * `?<avatar_changed>` aux avatars. Hosting ne la transmet pas telle quelle à la fonction (constaté en ligne le 11 décembre
 * 2026 : une règle limitée à ces formes exactes ne reconnaissait aucune requête réelle) : sa forme n'est donc pas contrôlée,
 * seulement sa longueur. Elle n'est jamais relayée à Leek Wars.
 */
const MAX_QUERY = 200;

/** Chemin de Leek Wars et extension pour un chemin demandé au relais, ou null s'il est refusé. */
export function assetPath(path: string): { upstream: string; ext: string } | null {
  const avatar = AVATAR_PATH.exec(path);
  if (avatar) return { upstream: `https://leekwars.com/avatar/${avatar[1]}.png`, ext: "png" };
  const m = ASSET_PATH.exec(path);
  if (!m || !ASSETS[m[3]]) return null;
  // Les sons ne sont jamais des images et inversement.
  const sound = m[3] === "mp3" || m[3] === "ogg" || m[3] === "wav";
  if (sound !== (m[1] === "sound")) return null;
  return { upstream: `https://leekwars.com/${m[1]}/${m[2]}.${m[3]}`, ext: m[3] };
}

/**
 * Chemin vers lequel rediriger une URL faite d'un chemin accepté et d'une chaîne de requête (`MAX_QUERY`), ou null.
 * La redirection ne fait aucun appel à Leek Wars et se garde en cache : faire varier la chaîne de requête ne contourne pas
 * le cache du fichier, qui n'existe que sous son chemin nu. La cible est toujours le chemin validé, relatif, même origine.
 */
export function assetRedirect(url: string): string | null {
  const q = url.indexOf("?");
  if (q < 0 || url.length - q > MAX_QUERY) return null;
  const path = url.slice(0, q);
  return assetPath(path) ? path : null;
}

/**
 * Contrôle de la réponse de Leek Wars pour une extension : type annoncé de la liste (ou `application/octet-stream`, que Leek
 * Wars envoie pour les `.wav`), signature du contenu conforme, taille sous le plafond. Rend la raison du refus, ou null.
 */
export function assetRefusal(ext: string, contentType: string, body: Buffer): string | null {
  const spec = ASSETS[ext];
  if (!spec) return "extension refusée";
  const type = contentType.split(";")[0].trim().toLowerCase();
  if (!spec.accept.includes(type) && type !== "application/octet-stream") return `type ${type || "absent"} pour .${ext}`;
  if (body.length === 0) return "vide";
  if (body.length > spec.max) return `trop gros (${body.length} octets)`;
  if (!spec.magic(body)) return `contenu qui n'est pas un .${ext}`;
  return null;
}

/** Plafond de taille d'une extension (pour refuser avant de lire le corps). */
export const assetMax = (ext: string): number => ASSETS[ext]?.max ?? 0;

/**
 * Relais des images, des avatars et des sons de leekwars.com pour le lecteur de combat, servi par le site Hosting du lecteur
 * sous `/image/**`, `/avatar/**` et `/sound/**` (le lecteur les charge par des chemins absolus sur sa propre origine, et Leek Wars n'envoie pas
 * d'en-tête CORS). Relais accepté par l'auteur du jeu (ADR-004). Le CDN de Hosting garde chaque fichier un mois : la fonction
 * n'est appelée qu'au premier affichage. Fichiers publics, aucune donnée d'utilisateur : pas de contrôle d'accès.
 * Le type envoyé est celui de l'extension, jamais celui de Leek Wars ; `nosniff` et une CSP fermée empêchent un fichier
 * ouvert directement d'exécuter du script sur l'origine du lecteur.
 */
export const lwAsset = onRequest(
  { invoker: "public", maxInstances: 4, concurrency: 40, cpu: 1, memory: "512MiB", timeoutSeconds: 30 },
  async (req, res) => {
    res.set("X-Content-Type-Options", "nosniff");
    // URL complète (`originalUrl`, chaîne de requête comprise) : `req.path` l'aurait ôtée. Suffixe de version du client :
    // redirection permanente vers le chemin nu, gardée en cache, sans appel à Leek Wars, quelle que soit la chaîne de requête.
    const to = req.method === "GET" ? assetRedirect(req.originalUrl) : null;
    if (to) {
      res.set("Cache-Control", "public, max-age=604800, s-maxage=2592000").redirect(301, to);
      return;
    }
    const a = req.method === "GET" ? assetPath(req.originalUrl) : null;
    if (!a) {
      res.set("Cache-Control", "no-store").status(404).send("Not found");
      return;
    }
    try {
      // Pas de redirection suivie : seul le chemin vérifié de leekwars.com est relayé.
      const r = await fetch(a.upstream, { redirect: "error", signal: AbortSignal.timeout(15_000) });
      const declared = Number(r.headers.get("content-length") ?? 0);
      if (!r.ok || declared > assetMax(a.ext)) {
        // Pas de cache sur un échec : un refus passager de Leek Wars ne doit pas masquer le fichier pendant des jours.
        await r.body?.cancel();
        if (r.ok) console.warn("Relais du lecteur : fichier trop gros", a.upstream, declared);
        res.set("Cache-Control", "no-store").status(404).send("Not found");
        return;
      }
      const body = Buffer.from(await r.arrayBuffer());
      const refus = assetRefusal(a.ext, r.headers.get("content-type") ?? "", body);
      if (refus) {
        console.warn("Relais du lecteur : réponse refusée", a.upstream, refus);
        res.set("Cache-Control", "no-store").status(404).send("Not found");
        return;
      }
      res.set("Content-Type", ASSETS[a.ext].type)
        .set("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; sandbox")
        // Avatar : un jour seulement, il change sous le même chemin (le compteur du client est ôté par la redirection).
        .set("Cache-Control", a.upstream.includes("/avatar/") ? "public, max-age=86400, s-maxage=86400" : "public, max-age=604800, s-maxage=2592000")
        .send(body);
    } catch (e) {
      console.error("Relais du lecteur échoué", a.upstream, e);
      res.set("Cache-Control", "no-store").status(502).send("Bad gateway");
    }
  },
);
