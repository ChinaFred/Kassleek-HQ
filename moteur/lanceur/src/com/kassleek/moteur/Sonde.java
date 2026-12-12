package com.kassleek.moteur;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.time.Duration;
import java.util.HashMap;
import java.util.HexFormat;
import java.util.Map;
import java.util.zip.GZIPInputStream;
import java.util.zip.GZIPOutputStream;

import com.leekwars.generator.Generator;
import com.leekwars.generator.fight.Fight;
import com.leekwars.generator.fight.FightListener;
import com.leekwars.generator.leek.RegisterManager;
import com.leekwars.generator.outcome.Outcome;
import com.leekwars.generator.polyglot.PolyglotEntityAI;
import com.leekwars.generator.polyglot.TypeScriptTranspiler;
import com.leekwars.generator.scenario.Scenario;
import com.leekwars.generator.state.Entity;
import com.leekwars.generator.test.LocalTrophyManager;
import com.leekwars.generator.util.Json;
import leekscript.compiler.JavaCompiler;
import leekscript.compiler.LeekScript;
import leekscript.compiler.resolver.NativeFileSystem;
import tools.jackson.databind.JsonNode;
import tools.jackson.databind.node.ArrayNode;
import tools.jackson.databind.node.ObjectNode;

/**
 * Sonde du moteur (Kass'leek HQ, jalon M1) : une tâche du job Cloud Run joue sa part des combats dans une seule JVM
 * (transpilation une fois), avec le générateur officiel de Leek Wars.
 *
 * Entrée : `ENTREE` (adresse signée en lecture, ou `file:` en essai local), JSON `moteur-sonde/1`, compressé gzip ou non :
 * sources des IA par chemin, combats de chaque tâche, adresse de sortie de chaque tâche. `CLOUD_RUN_TASK_INDEX` choisit la
 * tâche (0 par défaut). Sortie : JSON `moteur-sonde-resultat/1` à l'adresse de la tâche (ou `SORTIE`, essai local), réécrit
 * après chaque combat (un arrêt brutal laisse les combats déjà joués). Le code des IA est une entrée non fiable : il ne tourne que dans le bac à sable du générateur, et ce
 * processus ne détient aucun secret.
 */
public final class Sonde {
	static final String FORMAT_ENTREE = "moteur-sonde/1";
	static final String FORMAT_SORTIE = "moteur-sonde-resultat/1";
	/** Plafonds durs, repris de la Function (`functions/src/engineProbe.ts`) : une entrée qui les dépasse est refusée. */
	static final int MAX_TACHES = 240;
	static final int MAX_COMBATS = 5;
	/**
	 * Budget de durée d'une tâche, compté depuis le script d'entrée (`BUDGET_TACHE_MS`, 55 min par défaut, sous le délai de
	 * 60 min du job) : un combat n'est lancé que si le plus long déjà joué par la tâche (10 min à défaut) tient encore dans le
	 * budget. La tâche finit alors proprement, `nonJoues` dit combien de combats elle a laissés, au lieu d'être annulée en
	 * plein combat par Cloud Run.
	 */
	static final long BUDGET_TACHE_MS = 55 * 60_000L;
	static final long COMBAT_PREVU_MS = 10 * 60_000L;
	static final int MAX_FICHIERS = 2000;
	static final long MAX_ENTREE_OCTETS = 20_000_000L;
	static final long MAX_SOURCES_OCTETS = 40_000_000L;
	/**
	 * Plage de taille signée dans l'adresse d'écriture (en-tête `x-goog-content-length-range`, `RESULT_RANGE` de
	 * `functions/src/engineProbe.ts`) : Cloud Storage refuse un résultat plus grand, et une adresse signée avec cet en-tête
	 * exige qu'il soit envoyé tel quel.
	 */
	static final String PLAGE_SORTIE = "0,200000";
	/**
	 * Archive des combats d'une tâche (déroulé et journaux, `Outcome.toJson()`) : une ligne JSON par combat, chacune dans son
	 * membre gzip, réécrite après chaque combat à l'adresse `archives[tâche]` de l'entrée (absente : rien n'est archivé).
	 * Bornée par l'en-tête signé ; un combat qui la ferait dépasser n'est pas archivé. Une archive non écrite ne fait jamais
	 * échouer la tâche.
	 */
	static final int MAX_ARCHIVE = 20_000_000;
	static final String PLAGE_ARCHIVE = "0," + MAX_ARCHIVE;
	static final int TEXTE = 300;

	static final HttpClient HTTP = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(20)).build();

	public static void main(String[] args) {
		long debutTache = parseLong(System.getenv("DEBUT_TACHE_MS"), System.currentTimeMillis());
		int tache = (int) parseLong(System.getenv("CLOUD_RUN_TASK_INDEX"), 0);
		Path travail = Path.of(System.getenv().getOrDefault("MOTEUR_TRAVAIL", "/tmp/moteur")).toAbsolutePath().normalize();
		ObjectNode sortie = Json.createObject();
		sortie.put("format", FORMAT_SORTIE);
		sortie.put("tache", tache);
		sortie.put("etat", "en_cours");
		sortie.putNull("erreur");
		sortie.put("debutTacheMs", debutTache);
		sortie.put("vcpu", Runtime.getRuntime().availableProcessors());
		// Garde-fou d'horloge par tour posé par entree.sh (défaut du moteur : 5 s), affiché par la carte.
		sortie.put("horlogeTourMs", parseLong(System.getenv("POLYGLOT_TURN_WALL_CLOCK_MS"), 5_000));
		ArrayNode combats = sortie.putArray("combats");
		String adresseSortie = null;
		int code = 0;
		try {
			String entree = System.getenv("ENTREE");
			if (entree == null || entree.isBlank()) throw new IllegalArgumentException("variable ENTREE absente");
			JsonNode e = Json.getMapper().readTree(new String(gunzipSiBesoin(lire(entree, MAX_ENTREE_OCTETS)), StandardCharsets.UTF_8));
			if (!FORMAT_ENTREE.equals(texte(e.get("format")))) throw new IllegalArgumentException("format d'entrée inattendu");
			sortie.put("sonde", texte(e.get("sonde")));
			JsonNode taches = e.get("taches"), sorties = e.get("sorties");
			if (taches == null || !taches.isArray() || taches.size() < 1 || taches.size() > MAX_TACHES) throw new IllegalArgumentException("taches : 1 à " + MAX_TACHES + " attendues");
			if (sorties == null || !sorties.isArray() || sorties.size() != taches.size()) throw new IllegalArgumentException("sorties : une par tâche attendue");
			if (tache < 0 || tache >= taches.size()) throw new IllegalArgumentException("tâche " + tache + " hors de l'entrée");
			// SORTIE : essai local seulement (fichier à la place de l'adresse signée) ; jamais posée sur Cloud Run.
			String forcee = System.getenv("SORTIE");
			adresseSortie = forcee != null && !forcee.isBlank() ? forcee : texte(sorties.get(tache));
			if (adresseSortie == null) throw new IllegalArgumentException("adresse de sortie absente");
			JsonNode archives = e.get("archives");
			String adresseArchive = archives != null && archives.isArray() && archives.size() == taches.size() ? texte(archives.get(tache)) : null;
			ByteArrayOutputStream archive = adresseArchive == null ? null : new ByteArrayOutputStream();
			int archives_ecrites = 0;
			JsonNode plan = taches.get(tache);
			if (!plan.isArray() || plan.size() < 1 || plan.size() > MAX_COMBATS) throw new IllegalArgumentException("combats : 1 à " + MAX_COMBATS + " par tâche");

			Path racine = travail.resolve("ia");
			ecrireSources(e.get("sources"), racine);

			JavaCompiler.setCacheDirectory(JavaCompiler.userCacheDirectory("leekwars-generator"));
			LeekScript.setFileSystem(new NativeFileSystem(racine.toString(), 0));
			Generator generator = new Generator();
			generator.setCache(true);
			sortie.put("jvmPretMs", System.currentTimeMillis());
			transpiler(e.get("sources"), sortie);
			ecrire(adresseSortie, sortie);

			long budget = Math.clamp(parseLong(System.getenv("BUDGET_TACHE_MS"), BUDGET_TACHE_MS), 60_000L, BUDGET_TACHE_MS);
			long plusLong = COMBAT_PREVU_MS;
			sortie.put("nonJoues", 0);
			for (int i = 0; i < plan.size(); i++) {
				if (System.currentTimeMillis() - debutTache + plusLong > budget) {
					sortie.put("nonJoues", plan.size() - i);
					System.err.println("Sonde : budget de durée atteint, " + (plan.size() - i) + " combat(s) non joué(s)");
					break;
				}
				int avant = archive == null ? 0 : archive.size();
				ObjectNode joue = jouer(generator, plan.get(i), travail.resolve("scenario-" + i + ".json"), archive);
				if (archive != null && archive.size() > avant) {
					try {
						archiver(adresseArchive, archive.toByteArray());
						archives_ecrites++;
						joue.put("archive", true);
					} catch (Exception w) {
						System.err.println("Sonde : archive non écrite : " + w);
					}
					sortie.put("archives", archives_ecrites);
				}
				plusLong = Math.max(plusLong, joue.path("ms").asLong(0));
				combats.add(joue);
				memoire(sortie);
				ecrire(adresseSortie, sortie);
			}
			sortie.put("etat", "fini");
		} catch (Throwable t) {
			System.err.println("Sonde : échec de la tâche " + tache + " : " + t);
			sortie.put("etat", "echec");
			sortie.put("erreur", couper(t.getClass().getSimpleName() + " : " + t.getMessage()));
			code = 1;
		}
		sortie.put("finMs", System.currentTimeMillis());
		memoire(sortie);
		if (adresseSortie != null) {
			try {
				ecrire(adresseSortie, sortie);
			} catch (Exception w) {
				System.err.println("Sonde : résultat non écrit : " + w);
				code = 2;
			}
		}
		System.out.println(sortie.toString());
		// Les fils de l'isolat GraalJS gardent la JVM en vie : sortie explicite.
		System.exit(code);
	}

	/**
	 * Statistiques du combat comptées par camp (0 ou 1). Le moteur rapporte sous la même erreur (too_much_ops) le budget
	 * d'opérations dépassé et les coupures dues au temps (chien de garde, attente, calcul natif) : le correctif du générateur
	 * (`moteur/generateur-horloge.patch`) compte ces dernières dans `PolyglotEntityAI.clockCuts()` juste avant de lever
	 * l'erreur, sur le fil du combat. Les combats d'une tâche se jouent l'un après l'autre : un compteur qui a avancé depuis
	 * la coupure précédente désigne une coupure à l'horloge. Le moteur compte aussi chaque coupure en erreur.
	 */
	static final class Compteurs extends LocalTrophyManager {
		final int[] coupures = new int[2];
		final int[] horloge = new int[2];
		final int[] erreurs = new int[2];
		final long[] tourMaxNs = new long[2];
		private long horlogeVue = PolyglotEntityAI.clockCuts();

		private static int camp(Entity e) {
			return e != null && e.getTeam() == 1 ? 1 : 0;
		}

		@Override
		public void tooMuchOperations(Entity entity) {
			super.tooMuchOperations(entity);
			if (PolyglotEntityAI.clockCuts() > horlogeVue) {
				horlogeVue = PolyglotEntityAI.clockCuts();
				horloge[camp(entity)]++;
			} else {
				coupures[camp(entity)]++;
			}
		}

		/** Durée d'un tour d'IA (invocations attribuées à leur camp), mesurée par le moteur. */
		@Override
		public void addTimes(Entity entity, long time, long operations) {
			super.addTimes(entity, time, operations);
			int c = camp(entity);
			tourMaxNs[c] = Math.max(tourMaxNs[c], time);
		}

		@Override
		public void error(Entity entity) {
			super.error(entity);
			erreurs[camp(entity)]++;
		}
	}

	/** Registres vides au départ de chaque combat : un combat n'hérite rien du précédent. */
	static final class Registres implements RegisterManager {
		private final Map<Integer, String> valeurs = new HashMap<>();

		@Override
		public String getRegisters(int leek) {
			return valeurs.get(leek);
		}

		@Override
		public void saveRegisters(int leek, String registers, boolean isNew) {
			valeurs.put(leek, registers);
		}
	}

	/** Joue un combat du plan et rend sa ligne de résultat ; un échec du moteur est rangé dans la ligne, pas levé. */
	static ObjectNode jouer(Generator generator, JsonNode c, Path fichier, ByteArrayOutputStream archive) throws IOException {
		ObjectNode r = Json.createObject();
		r.put("cle", texte(c.get("cle")));
		r.put("adversaire", texte(c.get("adversaire")));
		int camp = c.path("camp").asInt(0);
		r.put("camp", camp);
		r.put("jumeau", texte(c.get("jumeau")));
		JsonNode scenario = c.get("scenario");
		if (camp != 1 && camp != 2 || scenario == null || !scenario.isObject()) {
			r.put("exception", "combat illisible (camp ou scénario)");
			return r;
		}
		r.put("graine", scenario.path("random_seed").asLong(0));
		Files.writeString(fichier, scenario.toString());
		Compteurs stats = new Compteurs();
		// Le moteur appelle l'écouteur à chaque tour puis une dernière fois après le calcul du vainqueur : il garde le combat,
		// seul accès à l'état final des poireaux (PV).
		Fight[] combat = new Fight[1];
		FightListener ecouteur = f -> combat[0] = f;
		long t0 = System.nanoTime();
		Outcome o;
		try {
			o = generator.runScenario(Scenario.fromFile(fichier.toFile()), ecouteur, new Registres(), stats);
		} catch (Throwable t) {
			r.put("ms", (System.nanoTime() - t0) / 1_000_000);
			r.put("exception", couper(t.getClass().getSimpleName() + " : " + t.getMessage()));
			return r;
		}
		r.put("ms", (System.nanoTime() - t0) / 1_000_000);
		int nous = camp - 1, eux = 1 - nous;
		r.put("tours", o.duration);
		// winner : index du camp gagnant (0 ou 1), -1 nul, -2 « tous vivants gagnent » (compté nul).
		r.put("vainqueur", o.winner == nous ? "nous" : o.winner == eux ? "eux" : "nul");
		ObjectNode ops = r.putObject("ops"), coupures = r.putObject("coupures"), horloge = r.putObject("coupuresHorloge");
		ObjectNode erreurs = r.putObject("erreurs"), tourMax = r.putObject("tourMaxMs");
		// coupures : budget d'opérations dépassé, comme sur le site ; coupuresHorloge : temps (banc trop lent ou IA qui bloque).
		coupures.put("nous", stats.coupures[nous]);
		coupures.put("eux", stats.coupures[eux]);
		horloge.put("nous", stats.horloge[nous]);
		horloge.put("eux", stats.horloge[eux]);
		// Erreurs hors coupures.
		erreurs.put("nous", Math.max(0, stats.erreurs[nous] - stats.coupures[nous] - stats.horloge[nous]));
		erreurs.put("eux", Math.max(0, stats.erreurs[eux] - stats.coupures[eux] - stats.horloge[eux]));
		tourMax.put("nous", stats.tourMaxNs[nous] / 1_000_000);
		tourMax.put("eux", stats.tourMaxNs[eux] / 1_000_000);
		pvFinaux(r, combat[0], nous);
		// Mémoire résidente après le combat : une croissance de combat en combat signale une fuite (tâche tuée faute de mémoire).
		Long rss = statut("VmRSS:");
		if (rss != null) r.put("rssMo", rss);
		if (o.exception != null) r.put("exception", couper(o.exception.getClass().getSimpleName() + " : " + o.exception.getMessage()));
		if (o.fight != null) {
			ObjectNode f = o.fight.toJSON();
			// Opérations par entité, clé = identifiant de l'entité dans le combat ; le camp se lit dans `leeks`.
			long[] parCamp = new long[2];
			for (JsonNode l : f.path("leeks")) {
				int team = l.path("team").asInt(0) - 1;
				if (team == 0 || team == 1) parCamp[team] += f.path("ops").path(String.valueOf(l.path("id").asInt(-1))).asLong(0);
			}
			ops.put("nous", parCamp[nous]);
			ops.put("eux", parCamp[eux]);
			r.put("empreinte", sha256(f.path("actions").toString()));
			if (archive != null) {
				try {
					ObjectNode ligne = Json.createObject();
					ligne.put("cle", texte(c.get("cle")));
					ligne.set("combat", o.toJson());
					ByteArrayOutputStream membre = new ByteArrayOutputStream();
					try (GZIPOutputStream gz = new GZIPOutputStream(membre)) {
						gz.write((ligne.toString() + "\n").getBytes(StandardCharsets.UTF_8));
					}
					if (archive.size() + membre.size() <= MAX_ARCHIVE) membre.writeTo(archive);
					else System.err.println("Sonde : archive pleine, combat non archivé");
				} catch (RuntimeException | IOException w) {
					System.err.println("Sonde : combat non archivé : " + w);
				}
			}
		}
		return r;
	}

	/**
	 * PV de fin de combat par camp (poireaux seuls, sans les invocations) : `pv` = somme des PV restants, `pvMax` = somme des
	 * PV max. Sert à mesurer la marge d'une victoire ou d'une défaite. Absent si le combat n'a pas tourné.
	 */
	static void pvFinaux(ObjectNode r, Fight combat, int nous) {
		if (combat == null) return;
		try {
			long[] pv = new long[2], max = new long[2];
			for (Entity e : combat.getState().getEntities().values()) {
				int team = e.getTeam();
				if (e.isSummon() || team != 0 && team != 1) continue;
				pv[team] += Math.max(0, e.getLife());
				max[team] += Math.max(0, e.getTotalLife());
			}
			ObjectNode p = r.putObject("pv"), m = r.putObject("pvMax");
			p.put("nous", pv[nous]);
			p.put("eux", pv[1 - nous]);
			m.put("nous", max[nous]);
			m.put("eux", max[1 - nous]);
		} catch (RuntimeException e) {
			System.err.println("Sonde : PV finaux illisibles : " + e);
		}
	}

	/**
	 * Transpile toutes les sources avant le premier combat, sous la clé du cache du générateur (chemin relatif, vérifié le
	 * 2026-12-11 : `TypeScriptTranspiler.isCached` après un combat). Mesure la transpilation à froid et la retire du premier
	 * combat, sous le chien de garde du transpileur (5 s par fichier en production, 60 s ici par `entree.sh`). Un échec n'est
	 * pas mis en cache : le combat retentera, comme sans cette étape.
	 */
	static void transpiler(JsonNode sources, ObjectNode sortie) {
		long t0 = System.nanoTime();
		int fichiers = 0, echecs = 0;
		for (var champ : sources.properties()) {
			fichiers++;
			try {
				if (!TypeScriptTranspiler.transpile(texte(champ.getValue()), champ.getKey()).ok()) echecs++;
			} catch (Throwable t) {
				echecs++;
			}
		}
		sortie.put("transpilationMs", (System.nanoTime() - t0) / 1_000_000);
		sortie.put("transpilationFichiers", fichiers);
		sortie.put("transpilationEchecs", echecs);
	}

	/** Écrit les sources sous `racine` : chemins relatifs `.ts` seulement, sans `..` ni segment caché, plafonds de nombre et de taille. */
	static void ecrireSources(JsonNode sources, Path racine) throws IOException {
		if (sources == null || !sources.isObject() || sources.size() < 1 || sources.size() > MAX_FICHIERS) {
			throw new IllegalArgumentException("sources : 1 à " + MAX_FICHIERS + " fichiers attendus");
		}
		Files.createDirectories(racine);
		long total = 0;
		for (var champ : sources.properties()) {
			String chemin = champ.getKey();
			if (!cheminSur(chemin)) throw new IllegalArgumentException("chemin d'IA refusé : " + couper(chemin));
			String code = texte(champ.getValue());
			if (code == null) throw new IllegalArgumentException("source illisible : " + couper(chemin));
			byte[] octets = code.getBytes(StandardCharsets.UTF_8);
			total += octets.length;
			if (total > MAX_SOURCES_OCTETS) throw new IllegalArgumentException("sources de plus de " + MAX_SOURCES_OCTETS + " octets");
			Path cible = racine.resolve(chemin).normalize();
			if (!cible.startsWith(racine)) throw new IllegalArgumentException("chemin d'IA hors de la racine : " + couper(chemin));
			Files.createDirectories(cible.getParent());
			Files.write(cible, octets);
		}
	}

	/** Chemin relatif d'IA : segments de 1 à 100 caractères, ni vide, ni `.`/`..`, ni caché, ni caractère de contrôle, `\` ou `:`, fin en `.ts`. */
	static boolean cheminSur(String chemin) {
		if (chemin == null || chemin.isEmpty() || chemin.length() > 500 || !chemin.endsWith(".ts")) return false;
		for (int i = 0; i < chemin.length(); i++) {
			char ch = chemin.charAt(i);
			if (ch < 0x20 || ch == 0x7f || ch == '\\' || ch == ':') return false;
		}
		for (String s : chemin.split("/", -1)) {
			if (s.isEmpty() || s.length() > 100 || s.startsWith(".")) return false;
		}
		return true;
	}

	/** Lit une adresse `https:` (signée) ou `file:` (essai local), refusée au-delà de `max` octets. */
	static byte[] lire(String adresse, long max) throws IOException, InterruptedException {
		URI uri = URI.create(adresse);
		if ("file".equals(uri.getScheme())) {
			Path p = Path.of(uri);
			if (Files.size(p) > max) throw new IOException("entrée de plus de " + max + " octets");
			return Files.readAllBytes(p);
		}
		if (!"https".equals(uri.getScheme())) throw new IOException("adresse d'entrée : https ou file attendu");
		HttpResponse<InputStream> res = HTTP.send(HttpRequest.newBuilder(uri).timeout(Duration.ofSeconds(120)).GET().build(),
				HttpResponse.BodyHandlers.ofInputStream());
		try (InputStream in = res.body()) {
			if (res.statusCode() != 200) throw new IOException("lecture de l'entrée refusée (" + res.statusCode() + ")");
			return borne(in, max);
		}
	}

	/** Écrit le résultat (JSON) : PUT sur l'adresse signée, trois essais ; ou fichier en essai local. */
	static void ecrire(String adresse, ObjectNode sortie) throws IOException, InterruptedException {
		byte[] octets = sortie.toString().getBytes(StandardCharsets.UTF_8);
		URI uri = URI.create(adresse);
		if ("file".equals(uri.getScheme())) {
			Files.write(Path.of(uri), octets);
			return;
		}
		if (!"https".equals(uri.getScheme())) throw new IOException("adresse de sortie : https ou file attendu");
		IOException derniere = null;
		for (int essai = 1; essai <= 3; essai++) {
			try {
				HttpResponse<String> res = HTTP.send(HttpRequest.newBuilder(uri).timeout(Duration.ofSeconds(30))
						.header("Content-Type", "application/json").header("x-goog-content-length-range", PLAGE_SORTIE)
						.PUT(HttpRequest.BodyPublishers.ofByteArray(octets)).build(),
						HttpResponse.BodyHandlers.ofString());
				if (res.statusCode() / 100 == 2) return;
				derniere = new IOException("écriture du résultat refusée (" + res.statusCode() + ")");
				if (res.statusCode() / 100 == 4) break; // adresse expirée ou refusée : un nouvel essai n'y changera rien
			} catch (IOException e) {
				derniere = e;
			}
			Thread.sleep(2000L * essai);
		}
		throw derniere;
	}

	/** Écrit l'archive des combats (gzip) : PUT sur l'adresse signée, deux essais. */
	static void archiver(String adresse, byte[] octets) throws IOException, InterruptedException {
		URI uri = URI.create(adresse);
		if ("file".equals(uri.getScheme())) {
			Files.write(Path.of(uri), octets);
			return;
		}
		if (!"https".equals(uri.getScheme())) throw new IOException("adresse d'archive : https ou file attendu");
		IOException derniere = null;
		for (int essai = 1; essai <= 2; essai++) {
			try {
				HttpResponse<String> res = HTTP.send(HttpRequest.newBuilder(uri).timeout(Duration.ofSeconds(60))
						.header("Content-Type", "application/gzip").header("x-goog-content-length-range", PLAGE_ARCHIVE)
						.PUT(HttpRequest.BodyPublishers.ofByteArray(octets)).build(),
						HttpResponse.BodyHandlers.ofString());
				if (res.statusCode() / 100 == 2) return;
				derniere = new IOException("écriture de l'archive refusée (" + res.statusCode() + ")");
				if (res.statusCode() / 100 == 4) break;
			} catch (IOException e) {
				derniere = e;
			}
			Thread.sleep(2000L);
		}
		throw derniere;
	}

	/** Pic de mémoire résidente du processus (VmHWM) et, s'il est lisible, pic du conteneur (cgroup v2 memory.peak), en Mo. */
	static void memoire(ObjectNode sortie) {
		ObjectNode m = sortie.putObject("memoire");
		Long hwm = statut("VmHWM:"), cgroup = null;
		try {
			Path peak = Path.of("/sys/fs/cgroup/memory.peak");
			if (Files.exists(peak)) cgroup = Long.parseLong(Files.readString(peak).trim()) / (1024 * 1024);
		} catch (Exception e) {
			System.err.println("Sonde : memory.peak illisible : " + e);
		}
		if (hwm == null) m.putNull("picRssMo"); else m.put("picRssMo", hwm);
		if (cgroup == null) m.putNull("picConteneurMo"); else m.put("picConteneurMo", cgroup);
	}

	/** Ligne de `/proc/self/status` (ex. `VmRSS:`, `VmHWM:`) en Mo, null si illisible. */
	static Long statut(String cle) {
		try {
			for (String l : Files.readAllLines(Path.of("/proc/self/status"))) {
				if (l.startsWith(cle)) return Long.parseLong(l.replaceAll("[^0-9]", "")) / 1024;
			}
		} catch (Exception e) {
			System.err.println("Sonde : /proc/self/status illisible : " + e);
		}
		return null;
	}

	static byte[] gunzipSiBesoin(byte[] octets) throws IOException {
		if (octets.length < 2 || (octets[0] & 0xff) != 0x1f || (octets[1] & 0xff) != 0x8b) return octets;
		try (InputStream in = new GZIPInputStream(new ByteArrayInputStream(octets))) {
			return borne(in, MAX_SOURCES_OCTETS + MAX_ENTREE_OCTETS);
		}
	}

	static byte[] borne(InputStream in, long max) throws IOException {
		ByteArrayOutputStream out = new ByteArrayOutputStream();
		byte[] buf = new byte[65536];
		long n = 0;
		for (int k; (k = in.read(buf)) > 0;) {
			n += k;
			if (n > max) throw new IOException("contenu de plus de " + max + " octets");
			out.write(buf, 0, k);
		}
		return out.toByteArray();
	}

	static String sha256(String s) {
		try {
			return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(s.getBytes(StandardCharsets.UTF_8)));
		} catch (Exception e) {
			throw new IllegalStateException(e);
		}
	}

	static String texte(JsonNode n) {
		return n != null && n.isString() ? n.asString() : null;
	}

	static String couper(String s) {
		if (s == null) return null;
		String t = s.replaceAll("[\\u0000-\\u001f\\u007f]", " ");
		return t.length() > TEXTE ? t.substring(0, TEXTE - 1) + "…" : t;
	}

	static long parseLong(String s, long defaut) {
		try {
			return s == null || s.isBlank() ? defaut : Long.parseLong(s.trim());
		} catch (NumberFormatException e) {
			return defaut;
		}
	}
}
