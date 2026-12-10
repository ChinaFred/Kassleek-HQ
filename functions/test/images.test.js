const test = require("node:test");
const assert = require("node:assert");
const { assetPath, assetRefusal } = require("../lib/images.js");

test("relais du lecteur : chemins réellement demandés par le lecteur acceptés", () => {
  for (const p of [
    "/image/weapon/b_laser.png",
    "/image/leek/svg/leek_11_back_green_metal_angry.svg",
    "/image/state/11.svg",
    "/image/no_avatar.png",
    "/image/charac/small/tp.png",
    "/image/icon/black/arrow-down-right-bold.svg",
    "/sound/move.mp3",
    "/sound/crit.wav",
  ]) {
    assert.ok(assetPath(p), p);
  }
  assert.deepStrictEqual(assetPath("/image/leek/svg/leek_1_front_green.svg"), {
    upstream: "https://leekwars.com/image/leek/svg/leek_1_front_green.svg",
    ext: "svg",
  });
});

test("relais du lecteur : traversée, hôte, extension et dossier hors liste refusés", () => {
  for (const p of [
    "/image/../api/farmer/get.png",
    "/image/..%2f..%2fapi.png",
    "/image/%2e%2e/x.png",
    "/image//evil.com/x.png",
    "/image/a/./b.png",
    "/image/.hidden.png",
    "/image/x.png.html",
    "/image/x.html",
    "/image/x.js",
    "/image/x",
    "/image/a/b/c/d/e/f.png", // cinq dossiers
    "/image/x.PNG",
    "/image/x.mp3", // un son sous /image
    "/sound/x.png", // une image sous /sound
    "/sound/x.svg",
    "/avatar/123.png",
    "/fonts/roboto-latin.woff2",
    "/lwimg/weapon/x.png",
    "image/x.png",
    "/image/x.png?v=1",
    "/image/x.png?", // chaîne de requête vide
    "/sound/move.mp3?redirect=https://evil.com",
    "/image/leek/svg/leek_1_front_green.svg?x#y",
    "/image/https://evil.com/x.png",
    "/image/x y.png",
    "/image/-x.png",
    "/image/" + "a".repeat(200) + ".png",
    "",
  ]) {
    assert.strictEqual(assetPath(p), null, p);
  }
});

test("relais du lecteur : type et contenu vérifiés contre l'extension, taille bornée", () => {
  const png = Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a]), Buffer.alloc(10)]);
  const wav = Buffer.concat([Buffer.from("RIFF\0\0\0\0WAVE", "latin1"), Buffer.alloc(10)]);
  assert.strictEqual(assetRefusal("png", "image/png", png), null);
  assert.strictEqual(assetRefusal("svg", "image/svg+xml; charset=utf-8", Buffer.from('<?xml version="1.0"?><svg/>')), null);
  assert.strictEqual(assetRefusal("svg", "image/svg+xml", Buffer.from("\n  <svg xmlns='x'/>")), null);
  // Leek Wars envoie les .wav en application/octet-stream : la signature tranche.
  assert.strictEqual(assetRefusal("wav", "application/octet-stream", wav), null);
  assert.strictEqual(assetRefusal("mp3", "audio/mpeg", Buffer.from("ID3\x03\0\0", "latin1")), null);

  assert.match(assetRefusal("png", "text/html; charset=UTF-8", png), /type text\/html/);
  assert.match(assetRefusal("png", "", png), /type absent/);
  assert.match(assetRefusal("svg", "image/svg+xml", Buffer.from("<!DOCTYPE html><html>")), /n'est pas un \.svg/);
  assert.match(assetRefusal("png", "application/octet-stream", Buffer.from("<html>")), /n'est pas un \.png/);
  assert.match(assetRefusal("mp3", "audio/mpeg", Buffer.alloc(5_000_001, 0xff)), /trop gros/);
  assert.strictEqual(assetRefusal("mp3", "audio/mpeg", Buffer.alloc(5_000_000, 0xff)), null);
  assert.match(assetRefusal("png", "image/png", Buffer.alloc(0)), /vide/);
  assert.match(assetRefusal("exe", "image/png", png), /extension refusée/);
});

test("relais du lecteur : une chaîne de requête donne 404 no-store, sans appel à Leek Wars", async () => {
  const { lwAsset } = require("../lib/images.js");
  const realFetch = global.fetch;
  let fetched = 0;
  global.fetch = async () => {
    fetched++;
    throw new Error("réseau interdit en test");
  };
  try {
    for (const url of ["/image/weapon/b_laser.png?v=1", "/sound/move.mp3?", "/image/x.png?redirect=https://evil.com"]) {
      const headers = {};
      let status = 200;
      const res = {
        set(k, v) { headers[k.toLowerCase()] = v; return this; },
        setHeader(k, v) { headers[k.toLowerCase()] = v; return this; },
        getHeader(k) { return headers[k.toLowerCase()]; },
        status(s) { status = s; return this; },
        send() { return this; },
        end() { return this; },
      };
      // Comme Express : `path` sans la chaîne de requête, `originalUrl` avec.
      const req = { method: "GET", path: url.split("?")[0], originalUrl: url, url, headers: {} };
      await lwAsset(req, res);
      assert.strictEqual(status, 404, url);
      assert.strictEqual(headers["cache-control"], "no-store", url);
    }
    assert.strictEqual(fetched, 0);
  } finally {
    global.fetch = realFetch;
  }
});
