const test = require("node:test");
const assert = require("node:assert");
const { kassleekBlock, ticketState } = require("../lib/tickets.js");

const BLOCK = /```kassleek[ \t]*\r?\n([\s\S]*?)\r?\n```/g; // expression de scripts/tickets/ticket.mjs (dépôt d'IA)

test("bloc kassleek : un seul bloc, JSON relu à l'identique par le contrat du dépôt d'IA", () => {
  const change = { type: "repliques", fichier: "src/Toolbox/Speeches.ts", tableau: "SPEECH_X", lignes: ["a \"b\" @c", "```"], avant: ["a"] };
  const blocks = [...("intro\n" + kassleekBlock(change) + "\nfin").matchAll(BLOCK)];
  assert.strictEqual(blocks.length, 1);
  assert.deepStrictEqual(JSON.parse(blocks[0][1]), change);
});

const bot = (body) => ({ user: { login: "github-actions[bot]" }, body, html_url: "u", created_at: "t" });
const me = (body) => ({ user: { login: "ChinaFred" }, author_association: "OWNER", body, html_url: "p", created_at: "t" });

test("ticket automatique : appliqué, en échec, en cours", () => {
  const ok = ticketState(true, { state: "closed" }, [bot("Appliqué : profil.\n\nCommit abc1234 sur `Master`")]);
  assert.strictEqual(ok.status, "applique");
  assert.strictEqual(ok.bot.commit, "abc1234");
  assert.strictEqual(ticketState(true, { state: "open", labels: [{ name: "automatique-en-echec" }] }, [bot("Non appliqué : x")]).status, "echec");
  assert.strictEqual(ticketState(true, { state: "open" }, []).status, "en-cours");
});

test("ticket à valider : attente, proposition, validé, refusé, traité", () => {
  assert.strictEqual(ticketState(false, { state: "open" }, [bot("x")]).status, "attente");
  const p = ticketState(false, { state: "open" }, [me("Proposition : changer X")]);
  assert.strictEqual(p.status, "propose");
  assert.strictEqual(p.proposal.body, "Proposition : changer X");
  assert.strictEqual(ticketState(false, { state: "open", labels: ["traitement-valide"] }, [me("P")]).status, "valide");
  const r = ticketState(false, { state: "closed", state_reason: "not_planned" }, [me("P"), me("Refusé par l'éleveur dans Kass'leek HQ.")]);
  assert.strictEqual(r.status, "refuse");
  assert.strictEqual(r.proposal.body, "P");
  assert.strictEqual(ticketState(false, { state: "closed", state_reason: "completed" }, []).status, "traite");
});

test("proposition : un commentaire d'un inconnu est ignoré", () => {
  const p = ticketState(false, { state: "open" }, [me("Vraie"), { user: { login: "x" }, author_association: "NONE", body: "Fausse" }]);
  assert.strictEqual(p.proposal.body, "Vraie");
  assert.strictEqual(ticketState(false, { state: "open" }, [{ user: { login: "x" }, author_association: "NONE", body: "F" }]).status, "attente");
});

test("ticket automatique fermé à la main comme traité après une réponse fausse du workflow : appliqué", () => {
  const t = ticketState(true, { state: "closed", state_reason: "completed" }, [bot("Non appliqué : fetch failed"), me("Appliqué : commit 0f8a8f1, version 10.")]);
  assert.strictEqual(t.status, "applique");
  assert.strictEqual(t.bot.commit, "0f8a8f1");
});
