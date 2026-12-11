const test = require("node:test");
const assert = require("node:assert");
const { assetPath, assetRefusal, assetRedirect } = require("../lib/images.js");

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

test("relais du lecteur : avatar (`/avatar/<id>.png`) relayé en PNG", () => {
  assert.deepStrictEqual(assetPath("/avatar/12345.png"), { upstream: "https://leekwars.com/avatar/12345.png", ext: "png" });
  assert.strictEqual(assetPath("/avatar/12345.png?1702291234"), null);
});

test("relais du lecteur : suffixes de version du client redirigés vers le chemin nu, toute autre chaîne refusée", () => {
  // Envoyés par le client épinglé : `?0` de toute texture, `?2` des chapeaux (`?2?0` en texture), compteur des avatars.
  for (const [url, to] of [
    ["/image/map/desert.png?0", "/image/map/desert.png"],
    ["/image/leek/svg/leek_4_front_green.svg?0", "/image/leek/svg/leek_4_front_green.svg"],
    ["/image/hat/christmas_hat.png?2?0", "/image/hat/christmas_hat.png"],
    ["/image/flag/fr.png?2", "/image/flag/fr.png"],
    ["/avatar/12345.png?1702291234", "/avatar/12345.png"],
    ["/sound/move.mp3?0", "/sound/move.mp3"],
  ]) {
    assert.strictEqual(assetRedirect(url), to, url);
  }
  // Toute chaîne de requête sur un chemin accepté est redirigée (Hosting ne la transmet pas telle quelle) : jamais relayée.
  for (const url of ["/image/map/desert.png?", "/image/map/desert.png?0=", "/image/map/desert.png?v=1", "/image/map/desert.png?2%3F0="]) {
    assert.strictEqual(assetRedirect(url), "/image/map/desert.png", url);
  }
  for (const url of [
    "/image/map/desert.png", // pas de chaîne de requête : relayé, pas redirigé
    "/image/map/desert.png?" + "1".repeat(250), // trop longue
    "/image/x.html?0", // chemin refusé : pas de redirection
    "/image/../api/x.png?0",
    "/avatar/123.svg?1",
    "/sound/x.png?0",
    "//evil.com/image/x.png?0",
  ]) {
    assert.strictEqual(assetRedirect(url), null, url);
  }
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
    "/fonts/roboto-latin.woff2",
    // Avatars : PNG seul, identifiant et compteur numériques, rien d'autre en chaîne de requête.
    "/avatar/123.svg",
    "/avatar/123.gif",
    "/avatar/123.PNG",
    "/avatar/0.png",
    "/avatar/012.png",
    "/avatar/abc.png",
    "/avatar/1/2.png",
    "/avatar/../image/x.png",
    "/avatar/123.png?",
    "/avatar/123.png?v=1",
    "/avatar/123.png?1&x=2",
    "/avatar/123.png?1#x",
    "/avatar/123.png?" + "1".repeat(13),
    "/avatar/12345678901.png",
    "/emblem/12.png",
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

test("relais du lecteur : suffixe de version redirigé (301 en cache), autre chaîne en 404 no-store, sans appel à Leek Wars", async () => {
  const { lwAsset } = require("../lib/images.js");
  const realFetch = global.fetch;
  let fetched = 0;
  global.fetch = async () => {
    fetched++;
    throw new Error("réseau interdit en test");
  };
  const call = async (url) => {
    const r = { headers: {}, status: 200, location: null };
    const res = {
      set(k, v) { r.headers[k.toLowerCase()] = v; return this; },
      setHeader(k, v) { r.headers[k.toLowerCase()] = v; return this; },
      getHeader(k) { return r.headers[k.toLowerCase()]; },
      status(s) { r.status = s; return this; },
      redirect(s, to) { r.status = s; r.location = to; return this; },
      send() { return this; },
      end() { return this; },
    };
    // Comme Express : `path` sans la chaîne de requête, `originalUrl` avec.
    await lwAsset({ method: "GET", path: url.split("?")[0], originalUrl: url, url, headers: {} }, res);
    return r;
  };
  try {
    // Chemin refusé, avec ou sans chaîne de requête : 404, jamais de redirection ni d'appel.
    for (const url of [
      "/image/weapon/b_laser.html?v=1",
      "/sound/move.png?",
      "/image/../x.png?redirect=https://evil.com",
      "/avatar/12.svg?redirect=https://evil.com",
      "/image/x.png?" + "1".repeat(250),
    ]) {
      const r = await call(url);
      assert.strictEqual(r.status, 404, url);
      assert.strictEqual(r.headers["cache-control"], "no-store", url);
    }
    for (const [url, to] of [["/image/map/desert.png?0", "/image/map/desert.png"], ["/image/hat/x.png?2?0", "/image/hat/x.png"], ["/avatar/12.png?99", "/avatar/12.png"], ["/image/x.png?redirect=https://evil.com", "/image/x.png"], ["/image/map/desert.png?0=", "/image/map/desert.png"]]) {
      const r = await call(url);
      assert.strictEqual(r.status, 301, url);
      assert.strictEqual(r.location, to, url);
      assert.match(r.headers["cache-control"], /^public, max-age=\d+/, url);
      assert.strictEqual(r.headers["x-content-type-options"], "nosniff", url);
    }
    assert.strictEqual(fetched, 0);
  } finally {
    global.fetch = realFetch;
  }
});
