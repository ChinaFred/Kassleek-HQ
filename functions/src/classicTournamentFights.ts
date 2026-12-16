import { onCall, HttpsError } from "firebase-functions/v2/https";
import { getFirestore } from "firebase-admin/firestore";
import { requireMember } from "./access";
import { lwGet } from "./leekwars";
import { entityFights } from "./classicTournaments";

/**
 * Combats d'un tournoi du jeu de l'appelant (`classicTournaments/{id}`), pour les revoir dans le lecteur : lus une fois par
 * `tournament/get/<id>` (public, hors quota de lecture des combats), puis gardés dans le document (`fights`, `fightIds`) dès
 * que le tournoi est fini pour l'entité. `fightForPlayer({jeu: true})` vérifie la propriété d'un combat par `fightIds`.
 */
export const classicTournamentFights = onCall({ timeoutSeconds: 30 }, async (req) => {
  const uid = await requireMember(req);
  const docId = String(req.data?.docId ?? "");
  if (!/^(solo|farmer|team)-\d+-\d+$/.test(docId)) throw new HttpsError("invalid-argument", "Tournoi inconnu.");
  const ref = getFirestore().doc(`classicTournaments/${docId}`);
  const d = await ref.get();
  if (!d.exists || d.get("ownerUid") !== uid) throw new HttpsError("not-found", "Tournoi inconnu.");
  const kept = d.get("fights");
  if (Array.isArray(kept) && d.get("fightsDone") === true) return { fights: kept };
  let tournament: unknown;
  try {
    tournament = await lwGet(`tournament/get/${d.get("tournamentId")}`);
  } catch (e: any) {
    console.error(`Tournoi ${docId} illisible`, e?.message ?? e);
    throw new HttpsError("unavailable", "Leek Wars ne rend pas ce tournoi : réessaie dans un instant.");
  }
  const fights = entityFights(tournament, Number(d.get("entityId")));
  // Fini pour l'entité : un tour perdu ou nul, ou la finale jouée.
  const fini = fights.some((f) => f.result !== "win") || fights.length >= 5;
  await ref.set({ fights, fightIds: fights.map((f) => f.fightId), fightsDone: fini }, { merge: true });
  return { fights };
});
