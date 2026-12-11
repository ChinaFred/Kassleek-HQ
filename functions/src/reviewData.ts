import { classifyCut, reloadTurn } from "./cuts";
import { tally, TallyFight } from "./fightSet";
import { logTurns, MAX_LOG_LINE, RawLogs, turnFacts } from "./reviewChecks";

/**
 * Données de la revue des combats (J12), en fonctions pures : verdict Elo d'une version et réduction des journaux de l'IA
 * (`fight/get-logs`) aux lignes de décision. Méthode : `docs/etude-revue-combats.md`.
 */

/** Fonction d'erreur (Abramowitz-Stegun 7.1.26, erreur < 1,5e-7). */
function erf(x: number) {
  const s = Math.sign(x);
  const a = Math.abs(x);
  const t = 1 / (1 + 0.3275911 * a);
  const y = 1 - ((((1.061405429 * t - 1.453152027) * t + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t * Math.exp(-a * a);
  return s * y;
}

/**
 * Score observé (victoire 1, nul 0,5) face au score attendu selon le talent des deux camps avant le combat (`fightSet.tally` :
 * talent des fermiers pour un combat fermier, talent moyen des poireaux sinon), et probabilité que le hasard explique un
 * écart au moins aussi grand (loi normale, bilatéral). `n` : combats dont les talents sont connus, seuls comptés.
 */
export function eloVerdict(fights: TallyFight[]) {
  const t = tally(fights);
  const gap = t.score - t.expected;
  const z = t.variance > 0 ? gap / Math.sqrt(t.variance) : 0;
  const chance = t.variance > 0 ? 1 - erf(Math.abs(z) / Math.SQRT2) : 1;
  const r = (v: number, d = 1) => Math.round(v * 10 ** d) / 10 ** d;
  return { n: t.rated, observed: r(t.score), expected: r(t.expected), gap: r(gap), chance: r(chance, 2) };
}

export type { RawLogs } from "./reviewChecks";

/** Lignes gardées à chaque tour : bilan, plan retenu, plan écarté qui infligeait plus, danger de la case finale. */
const BASE = [/^\[History\]/, /^\[Book\] chosen/, /^\[Book\] unchosen with more damage/, /^\[Book\] danger by enemy/];
/**
 * Lignes gardées aux tours détaillés : suites du faisceau avec leur total (`beam`), prévision du tour 2, carte de danger et cases
 * atteignables, soins, boucliers et vol de vie adverses simulés, éclaireur, invocation, profondeur, pertes lues, ordres et
 * tours des bulbes, cases que les alliés retirent au chef (`allies block`, `route`, fiche 328 du dépôt d'IA).
 */
const DETAIL = [
  /^\[Book\] beam /, /^\[Book\] turn-2 forecast/, /^\[Threat\]/, /^\[Reachable\]/, /^\[Book\] enemy (heal per simulated turn|shields by turn|life steal|bulbs)/,
  /^\[Book\] scout/, /^\[Book\] summon:/, /^\[Book\] fight end/, /^\[Book\] profile /, /^\[Book\] later aids/, /^\[EnemyMemory\] losses since my turn/,
  /^\[Team\] (bulb|objective|orders)/, /^\[Bulb\] exit/, /^\[Book\] allies block/, /^\[Book\] route:/,
];
/** Nombres flottants bruts du journal (`707.5999999999999`) écrits à une décimale : même valeur, moins de caractères. */
export const tidy = (line: string) => line.replace(/(?<![\d.])-?\d{1,20}\.\d{4,30}/g, (x) => Number(x).toFixed(1));

/** Largeur d'une ligne : une ligne `beam` porte jusqu'à trois tours simulés. */
const widthOf = (text: string) => (text.startsWith("[Book] beam ") ? 380 : 260);

/** `[1, 2, 3, 5]` -> « 1-3, 5 ». */
export function ranges(nums: number[]): string {
  const v = [...new Set(nums)].sort((a, b) => a - b);
  const out: string[] = [];
  for (let i = 0; i < v.length; i++) {
    let j = i;
    while (j + 1 < v.length && v[j + 1] === v[j] + 1) j++;
    out.push(j > i ? `${v[i]}-${v[j]}` : `${v[i]}`);
    i = j;
  }
  return out.join(", ");
}

/**
 * Réduit le journal d'un combat pour Claude, tour par tour (`logTurns` : une ligne `[History] T<n>` ferme un tour). Chaque tour
 * garde ses lignes `BASE` ; les tours qui comptent gardent aussi leurs lignes `DETAIL`, dans cet ordre de priorité : tours de
 * `focus`, 3 derniers tours (autour de la mort), 3 tours suivis des plus fortes pertes, tours à 0 PT, tours au plan écarté
 * mortel, puis les autres du dernier au premier, tant que le tout tient en `budget` caractères. Si les lignes `BASE` dépassent
 * la moitié du budget, les tours les moins prioritaires sont omis. Chaque ligne commence par son tour (`T12`, `T12 bulbes` :
 * tours des bulbes, cases que les alliés retirent au chef (`allies block`, `route`, fiche 328 du dépôt d'IA).de la manche précédente) et est coupée à `widthOf`. La troncature est annoncée (`troncature`). Compte
 * aussi, selon `classifyCut`, les recherches écourtées (l'IA tient son budget : normal) et les coupures du jeu vues par le
 * journal (rechargement du module ; une par entité et par tour, les actions AI_ERROR ne sont pas lues ici).
 */
export function reduceLogs(raw: RawLogs | null | undefined, budget = 16_000, focus: number[] = []) {
  let searchCuts = 0;
  const reloads = new Set<string>();
  let version: string | null = null;
  let profile: string | null = null;
  for (const farmer of Object.values(raw ?? {})) {
    for (const a of Object.keys(farmer).map(Number).sort((x, y) => x - y)) {
      for (const entry of farmer[String(a)] ?? []) {
        const text = String(entry?.[2] ?? "").slice(0, MAX_LOG_LINE).trim();
        const kind = classifyCut(text);
        if (kind === "ecourtee") searchCuts++;
        else if (kind === "jeu") reloads.add(`${entry[0]}:${reloadTurn(text) ?? a}`);
        if (text.startsWith("Version :")) version ??= text.slice(0, 120);
        else if (text.startsWith("Profil ")) profile ??= text.slice(0, 300);
      }
    }
  }
  const turns = logTurns(raw);
  const multi = new Set(turns.map((t) => t.module)).size > 1;
  type Entry = { text: string; detail: boolean };
  const blocks = turns.map((t, i) => {
    const tag = `${multi ? `e${t.module.split(":")[1]} ` : ""}T${t.turn ?? "?"}`;
    // Coupée avant `tidy` (au triple de sa largeur : `tidy` raccourcit les nombres), puis à sa largeur.
    const cut = (l: string) => tidy(l.slice(0, 3 * widthOf(l))).slice(0, widthOf(l));
    const entries: Entry[] = [
      ...t.bulb.filter((l) => BASE.some((re) => re.test(l)) || DETAIL.some((re) => re.test(l))).map((l) => ({ text: `${tag} bulbes ${cut(l)}`, detail: true })),
      ...t.own.flatMap((l) => (BASE.some((re) => re.test(l)) ? [{ text: `${tag} ${cut(l)}`, detail: false }]
        : DETAIL.some((re) => re.test(l)) ? [{ text: `${tag} ${cut(l)}`, detail: true }] : [])),
    ];
    const size = (detail: boolean) => entries.filter((e) => e.detail === detail).reduce((s, e) => s + e.text.length + 1, 0);
    return { i, turn: t.turn, module: t.module, facts: turnFacts(t), entries, base: size(false), detail: size(true) };
  });
  // Priorité des tours (indices dans `blocks`) : focus, fin du combat, fortes pertes, 0 PT, écarté mortel, puis du dernier au premier.
  const order: number[] = [];
  const add = (list: typeof blocks) => {
    for (const b of list) if (!order.includes(b.i)) order.push(b.i);
  };
  const latest = [...blocks].reverse();
  const lossAfter = (b: (typeof blocks)[number]) =>
    blocks.find((x) => x.module === b.module && b.turn !== null && x.turn === b.turn + 1)?.facts.history?.taken ?? 0;
  add(blocks.filter((b) => b.turn !== null && focus.includes(b.turn)));
  for (const m of new Set(blocks.map((b) => b.module))) add(latest.filter((b) => b.module === m).slice(0, 3));
  add([...blocks].filter((b) => lossAfter(b) > 0).sort((a, b) => lossAfter(b) - lossAfter(a)).slice(0, 3));
  add(latest.filter((b) => b.facts.history?.tpUsed === 0));
  add(latest.filter((b) => typeof b.facts.unchosen === "object" && b.facts.unchosen !== null && /lethal/.test(b.facts.unchosen.reason)));
  add(latest);
  const omitted = new Set<number>();
  let size = blocks.reduce((s, b) => s + b.base, 0);
  for (let k = order.length - 1; k >= 0 && size > budget / 2; k--) {
    omitted.add(order[k]);
    size -= blocks[order[k]].base;
  }
  const detailed = new Set<number>();
  for (const i of order) {
    if (omitted.has(i) || !blocks[i].detail || size + blocks[i].detail > budget) continue;
    detailed.add(i);
    size += blocks[i].detail;
  }
  const lines = [
    ...(profile ? [profile] : []),
    ...blocks.flatMap((b) => (omitted.has(b.i) ? [] : b.entries.filter((e) => !e.detail || detailed.has(b.i)).map((e) => e.text))),
  ];
  const turnsOf = (pick: (b: (typeof blocks)[number]) => boolean) => blocks.filter((b) => b.turn !== null && pick(b)).map((b) => b.turn!);
  const toursDetailles = turnsOf((b) => detailed.has(b.i));
  const toursResumes = turnsOf((b) => !omitted.has(b.i) && !detailed.has(b.i) && b.detail > 0);
  const toursOmis = turnsOf((b) => omitted.has(b.i));
  const truncated = toursResumes.length > 0 || toursOmis.length > 0;
  return {
    version, searchCuts, gameCuts: reloads.size, truncated, lines, toursDetailles,
    troncature: truncated
      ? `journal réduit à ${budget} caractères : tours détaillés ${ranges(toursDetailles) || "aucun"} ; tours résumés (bilan, plan retenu, plan ` +
        `écarté, danger de la case finale seulement) ${ranges(toursResumes) || "aucun"} ; tours omis ${ranges(toursOmis) || "aucun"}`
      : null,
  };
}

// ---- Passe contradictoire et mémoire des verdicts ----

/**
 * Tours cités par les faits des failles, par combat lu (`T12`, `tour 12`, `T35 à T44` : les deux bornes). Un fait sans numéro de
 * combat lu vaut pour tous. Sert à détailler ces tours dans le journal donné à la passe contradictoire.
 */
export function focusOf(failles: any[], fightIds: number[]): Map<number, number[]> {
  const out = new Map<number, Set<number>>(fightIds.map((id) => [id, new Set<number>()]));
  for (const f of failles ?? []) {
    for (const x of f?.faits ?? []) {
      const text = `${x?.source ?? ""} ${x?.texte ?? ""}`;
      const turns = [...text.matchAll(/\b(?:T|tours? )(\d{1,2})\b/g)].map((m) => Number(m[1])).filter((t) => t >= 1 && t <= 64);
      const named = fightIds.filter((id) => text.includes(String(id)));
      for (const id of named.length ? named : fightIds) for (const t of turns) out.get(id)!.add(t);
    }
  }
  return new Map([...out].map(([id, s]) => [id, [...s].sort((a, b) => a - b)]));
}

export const CONTROL_VERDICTS = ["confirmée", "infirmée", "non tranchée"] as const;
export type ControlVerdict = (typeof CONTROL_VERDICTS)[number];
export type Control = { verdict: ControlVerdict; motif: string; ligne: string };

/**
 * Avis de la passe contradictoire posés sur les failles (`controle`), dans l'ordre. Un avis absent, en double, hors des failles
 * ou d'un verdict inconnu laisse la faille « non tranchée » : seul un « confirmée » explicite ouvre droit à un ticket.
 */
export function applyControl(failles: any[], avis: unknown): any[] {
  const list = Array.isArray((avis as any)?.avis) ? (avis as any).avis : [];
  const seen = new Set<number>();
  const byIndex = new Map<number, Control>();
  for (const a of list) {
    const i = Number(a?.faille) - 1;
    if (!Number.isInteger(i) || i < 0 || i >= failles.length || seen.has(i)) {
      if (Number.isInteger(i)) byIndex.delete(i);
      continue;
    }
    seen.add(i);
    if (!CONTROL_VERDICTS.includes(a?.verdict)) continue;
    byIndex.set(i, { verdict: a.verdict, motif: String(a?.motif ?? "").slice(0, 1200), ligne: String(a?.ligneDecisive ?? "").slice(0, 600) });
  }
  return failles.map((f, i) => ({
    ...f,
    controle: byIndex.get(i) ?? { verdict: "non tranchée", motif: "Aucun avis valable de la passe contradictoire sur cette faille.", ligne: "" },
  }));
}

/** Failles laissées « non tranchée » quand la passe contradictoire n'a pas pu se faire. */
export const uncontrolled = (failles: any[], why: string) =>
  failles.map((f) => ({ ...f, controle: { verdict: "non tranchée", motif: `Passe contradictoire impossible : ${why}`.slice(0, 600), ligne: "" } }));

/** Une faille ne devient un ticket que si la passe contradictoire l'a confirmée. */
export const ticketAllowed = (f: any) => f?.controle?.verdict === "confirmée";

/** Taille maximale de la fiche « avant de juger » jointe à la revue (caractères). */
export const SHEET_MAX_CHARS = 12_000;

/** Fiche lue sur GitHub (contenu base64 de l'API `contents`), coupée à `SHEET_MAX_CHARS` ; la coupure est annoncée. */
export function sheetOf(content: unknown, path: string) {
  const text = Buffer.from(String(content ?? ""), "base64").toString("utf8");
  const tronquee = text.length > SHEET_MAX_CHARS;
  return { source: path, tronquee, texte: tronquee ? text.slice(0, SHEET_MAX_CHARS) : text };
}

/** Un ticket déjà tranché du dépôt d'IA, résumé pour la revue : titre, état, étiquettes, dernier commentaire coupé à `max`. */
export function verdictEntry(issue: any, comments: any[], max = 1000) {
  const last = [...(comments ?? [])].reverse().find((c) => String(c?.body ?? "").trim());
  const body = String(last?.body ?? "").trim();
  return {
    numero: Number(issue?.number), titre: String(issue?.title ?? "").slice(0, 160), etat: issue?.state === "closed" ? "fermé" : "ouvert",
    etiquettes: (issue?.labels ?? []).map((l: any) => String(l?.name ?? l)).slice(0, 6),
    dernierCommentaire: body.length > max ? `${body.slice(0, max)}… (coupé)` : body || null,
  };
}

/** Fiches ouvertes d'un dossier de plan (`refactoring/NNN-titre.md`) : numéro et titre lisible, 40 au plus, les plus récentes. */
export function openSheets(files: any[]): string[] {
  return (files ?? [])
    .map((f) => /^(\d+)-(.+)\.md$/.exec(String(f?.name ?? "")))
    .filter((m): m is RegExpExecArray => m !== null)
    .sort((a, b) => Number(b[1]) - Number(a[1]))
    .slice(0, 40)
    .map((m) => `${m[1]} ${m[2].replace(/-/g, " ")}`.slice(0, 90));
}
