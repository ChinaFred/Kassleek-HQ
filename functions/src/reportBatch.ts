import { HttpsError } from "firebase-functions/v2/https";
import { REPORT_VERSION } from "./fightReport";

/**
 * Règles de l'analyse en lot des journaux (`analyzeReports`, `analysis.ts`), lancée par « Décrypter avec Claude » avant
 * l'appel à Claude. Fonctions pures, testées par `test/reportBatch.test.js`. `needsReport` existe aussi côté app
 * (`journalAAnalyser`, `lib/features/stats/stats.dart`) : cas partagés dans `test/fixtures/report-todo.json`.
 */

/** Combats au plus par appel : l'app découpe la liste et relance tant qu'il en reste. */
export const MAX_IDS = 200;
/** Combats lus sur Leek Wars par jour (UTC) et par utilisateur, pour ne pas marteler le site. */
export const DAILY_FIGHTS = 2000;
/** Budget de temps d'un appel, sous le délai de la Function (300 s). */
export const BUDGET_MS = 150_000;
/** Délai avant de retenter en lot un combat dont le détail n'a pas pu être lu (`indicatorsFailedAt`). */
export const DETAIL_RETRY_MS = 24 * 3600 * 1000;
/** Âge sous lequel un journal refusé n'est pas encore prêt (même seuil que l'archivage). */
export const LOGS_NOT_READY_S = 600;

/** Liste d'ids envoyée par l'app : entiers positifs, dédoublonnés, `max` au plus. Lève `invalid-argument` sinon. */
export function parseFightIds(value: unknown, max = MAX_IDS): number[] {
  if (!Array.isArray(value) || value.length === 0) throw new HttpsError("invalid-argument", "Aucun combat à analyser.");
  if (value.length > max) throw new HttpsError("invalid-argument", `${max} combats au plus par appel.`);
  const ids = value.map((v) => (typeof v === "number" ? v : NaN));
  if (ids.some((n) => !Number.isSafeInteger(n) || n <= 0)) throw new HttpsError("invalid-argument", "Identifiant de combat invalide.");
  return [...new Set(ids)];
}

/** Le journal du combat reste à analyser : pas de rapport à la version courante, et journal pas marqué indisponible. */
export function needsReport(f: any): boolean {
  return f?.fightReportUnavailable == null && f?.fightReport?.version !== REPORT_VERSION;
}

export type ReportState = "a-faire" | "a-jour" | "indisponible" | "recent" | "refuse";

/**
 * Sort d'un combat dans le lot. `refuse` : absent, d'un autre utilisateur, pas terminé ou combat de test. `recent` : journal
 * illisible il y a moins de `retryMs` (session refusée) : pas de nouvel appel à Leek Wars.
 */
export function reportState(f: any, uid: string, nowMs: number, retryMs: number): ReportState {
  if (!f || f.ownerUid !== uid || f.status !== "done" || f.context === 0) return "refuse";
  if (f.fightReportUnavailable != null) return "indisponible";
  if (!needsReport(f)) return "a-jour";
  const since = (t: any) => (t?.toMillis ? nowMs - Number(t.toMillis()) : Infinity);
  return since(f.fightReportFailedAt) < retryMs || since(f.indicatorsFailedAt) < DETAIL_RETRY_MS ? "recent" : "a-faire";
}

/** Arrêt du lot avant une requête à Leek Wars : budget de temps écoulé, ou plafond du jour atteint. */
export class BatchStop extends Error {
  constructor(readonly reason: "budget" | "plafond") {
    super(reason === "budget" ? "Budget de temps de l'appel écoulé." : `Plafond de ${DAILY_FIGHTS} combats par jour atteint.`);
  }
}

/**
 * Garde des requêtes à Leek Wars d'un appel en lot. `before` d'un combat est appelée avant chaque requête : elle lève
 * `BatchStop` si le budget de temps est écoulé, ou si le plafond réservé est atteint (un combat compte une fois). `cancel`
 * retire le combat interrompu du compte ; `unused` est la part de la réservation à rendre.
 */
export class LeekWarsGate {
  spent = 0;
  constructor(readonly reserved: number, readonly deadline: number, private readonly now: () => number = Date.now) {}

  forFight() {
    let counted = false;
    return {
      before: () => {
        if (this.now() >= this.deadline) throw new BatchStop("budget");
        if (counted) return;
        if (this.spent >= this.reserved) throw new BatchStop("plafond");
        this.spent++;
        counted = true;
      },
      cancel: () => {
        if (counted) this.spent--;
        counted = false;
      },
    };
  }

  get unused(): number {
    return this.reserved - this.spent;
  }
}

/** Combats réservés dans le plafond du jour : ce qui reste, sans dépasser la demande. */
export function reservation(used: number, cap: number, asked: number): number {
  return Math.max(0, Math.min(cap - (Number.isFinite(used) ? used : cap), asked));
}

/**
 * Leek Wars ne rend plus le journal : refus 404 ou 410 sur un combat de plus de 10 minutes (purgé). Un 403 (session ou
 * droit refusé) n'est pas une preuve de purge : il compte en erreur et sera retenté.
 */
export function logsGoneFor(status: number | null, ageS: number): boolean {
  return status != null && [404, 410].includes(status) && ageS >= LOGS_NOT_READY_S;
}
