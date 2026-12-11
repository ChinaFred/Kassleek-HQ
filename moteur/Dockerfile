# Image du moteur de combat de Kass'leek HQ (programme séparé, ADR-005) : générateur officiel de Leek Wars
# (leek-wars/leek-wars-generator, licence MIT) cloné au commit épinglé, plus le lanceur de la sonde (lanceur/) et son script
# d'entrée. Aucun secret au build ni dans l'image. Construite par le workflow « Moteur de combat » (.github/workflows/moteur.yml) :
#   docker build -t kassleek-moteur moteur/
# Le fat jar embarque une bibliothèque native linux-amd64/glibc (isolat GraalJS) : base glibc, image amd64 (le workflow
# construit avec --platform linux/amd64, la seule plateforme de Cloud Run).

# Images de base épinglées par empreinte (index multi-architecture de eclipse-temurin:25-jdk, relevé le 2026-12-11), lues
# sur le miroir Docker Hub de Google : même empreinte, donc même contenu, sans la limite de débit anonyme de Docker Hub.
ARG BASE=mirror.gcr.io/library/eclipse-temurin:25-jdk@sha256:a3004be8af9de358fb952d3535a3c3475d16d32430b9dff29f91a6fb8f9c8677

# ---- build ---------------------------------------------------------------
# hadolint ignore=DL3006
FROM ${BASE} AS build
# hadolint ignore=DL3008
RUN apt-get update \
 && apt-get install -y --no-install-recommends git curl unzip \
 && rm -rf /var/lib/apt/lists/*
# Générateur et sous-module leekscript : commits épinglés (changer de moteur = changer ces deux lignes, puis mesurer).
ARG GENERATOR_REPO=https://github.com/leek-wars/leek-wars-generator
ARG GENERATOR_COMMIT=789c5344612a04da5e6586f7519c9208aa7d87b3
ARG LEEKSCRIPT_COMMIT=7fc9c7298d7637dfc9c3f8987c28edf7a4b2f4ef
WORKDIR /src
RUN git init -q . \
 && git remote add origin "$GENERATOR_REPO" \
 && git fetch -q --depth 1 origin "$GENERATOR_COMMIT" \
 && git checkout -q FETCH_HEAD \
 && test "$(git rev-parse HEAD)" = "$GENERATOR_COMMIT" \
 && git submodule update -q --init --depth 1 leekscript \
 && test "$(git -C leekscript rev-parse HEAD)" = "$LEEKSCRIPT_COMMIT"
# Gradle : même version et même empreinte que gradle/wrapper/gradle-wrapper.properties du générateur épinglé.
ARG GRADLE_VERSION=9.2.1
ARG GRADLE_SHA256=72f44c9f8ebcb1af43838f45ee5c4aa9c5444898b3468ab3f4af7b6076c5bc3f
RUN curl -fsSL -o /tmp/gradle.zip "https://services.gradle.org/distributions/gradle-${GRADLE_VERSION}-bin.zip" \
 && echo "${GRADLE_SHA256}  /tmp/gradle.zip" | sha256sum -c - \
 && unzip -q /tmp/gradle.zip -d /opt \
 && rm /tmp/gradle.zip
# Isolat GraalJS : téléchargé et vérifié (sha256) par le script du générateur, d'après libs/isolate-image.txt.
RUN sh libs/fetch-isolate.sh
# Correctif de l'horloge (écart assumé avec la production, ADR-005) : le build échoue s'il ne s'applique plus au commit épinglé.
COPY generateur-horloge.patch /tmp/generateur-horloge.patch
RUN git apply --check /tmp/generateur-horloge.patch \
 && git apply /tmp/generateur-horloge.patch \
 && grep -q 'POLYGLOT_TURN_WALL_CLOCK_MS' src/main/java/com/leekwars/generator/polyglot/PolyglotEntityAI.java
RUN /opt/gradle-${GRADLE_VERSION}/bin/gradle --no-daemon -q jar \
 && test -f generator.jar
COPY lanceur/src /lanceur/src
RUN mkdir -p /lanceur/classes \
 && javac -encoding UTF-8 -cp generator.jar -d /lanceur/classes /lanceur/src/com/kassleek/moteur/Sonde.java \
 && jar --create --file /lanceur/lanceur.jar -C /lanceur/classes .

# ---- runtime -------------------------------------------------------------
# Un JDK et pas un JRE : le générateur compile les IA LeekScript avec javac.
# hadolint ignore=DL3006
FROM ${BASE}
WORKDIR /app
COPY --from=build /src/generator.jar /app/generator.jar
COPY --from=build /src/data /app/data
COPY --from=build /src/LICENSE /app/LICENSE-generateur.txt
COPY --from=build /src/THIRD-PARTY-NOTICES.md /app/THIRD-PARTY-NOTICES.md
COPY --from=build /lanceur/lanceur.jar /app/lanceur.jar
COPY entree.sh /app/entree.sh
# Utilisateur sans droits ; son dossier garde les IA compilées le temps du conteneur.
RUN chmod 0555 /app/entree.sh && useradd --create-home --uid 10001 moteur
USER 10001
ENTRYPOINT ["/app/entree.sh"]
