import { onSchedule } from "firebase-functions/v2/scheduler";
import { getFirestore } from "firebase-admin/firestore";
import { ACCOUNTS_KEY } from "./crypto";
import { credentialsMarked } from "./fights";
import { releveClassements } from "./aiTournamentResults";
import { releveTournoi } from "./aiTournament";

/**
 * Relevé horaire du tournoi d'IA pour chaque membre qui a un compte valide : classements de toutes les semaines
 * (`releveClassements`), puis listes des combats de la semaine jouée (`releveTournoi` avec `details: 0` : une requête par nuit,
 * aucun `fight/get`, donc rien du quota de lecture des combats). Chaque relevé est repris tant qu'il en reste, dans un budget
 * total ; la suite se reprend à l'heure suivante. Le détail des combats reste à la demande (page d'une manche).
 */
const TOTAL_MS = 240_000;
const STEP_MS = 30_000;

export const tournamentHourly = onSchedule(
  { schedule: "every 60 minutes", secrets: [ACCOUNTS_KEY], timeoutSeconds: 300, memory: "512MiB", retryCount: 0 },
  async () => {
    const until = Date.now() + TOTAL_MS;
    const accounts = await getFirestore().collection("accounts").get();
    const owners = [...new Set(accounts.docs.filter((d) => !credentialsMarked(d.data())).map((d) => d.get("ownerUid"))
      .filter((u): u is string => typeof u === "string" && u.length > 0))];
    for (const uid of owners) {
      for (const [name, step] of [
        ["classements", () => releveClassements(uid, STEP_MS)],
        ["combats", () => releveTournoi(uid, { details: 0 }, STEP_MS)],
      ] as const) {
        for (let n = 0; n < 8 && Date.now() + STEP_MS < until; n++) {
          const r: any = await step().catch((e: any) => {
            console.error(`Relevé horaire du tournoi d'IA (${name}) de ${uid} échoué`, e?.message ?? e);
            return null;
          });
          if (!r?.more) break;
        }
      }
    }
  },
);
