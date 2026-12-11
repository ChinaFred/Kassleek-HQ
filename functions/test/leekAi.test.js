const { test } = require("node:test");
const assert = require("node:assert");
const { aiChoices } = require("../lib/leekAi.js");

test("aiChoices : sans le fichier de version, sans doublon, trié", () => {
  assert.deepStrictEqual(aiChoices(["Main/Kassbi.ts", "DEPLOYED.ts", "Lib/Util.ts", "Main/Kassbi.ts"]), ["Lib/Util.ts", "Main/Kassbi.ts"]);
});
