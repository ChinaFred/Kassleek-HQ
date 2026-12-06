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
