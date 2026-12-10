/// Lecteur officiel de Leek Wars : programme séparé sous GPL v3, servi par son propre site Hosting (ADR-004).
/// L'app n'en importe rien (sources dans `lecteur/`) : elle l'affiche (iframe sur le web, WebView sur Android) et lui envoie le rapport.
///
/// Protocole : le lecteur annonce `kassleek:ready` (à la page parente sur le web, au canal [canalLecteur] sur
/// Android), puis reçoit `{type: 'kassleek:fight', fight}` par `postMessage`, venant de l'origine passée en `?origin=`.
/// Le lecteur n'accepte comme `?origin=` qu'une liste fermée (`lecteur/overlay/src/lecteur/lecteur.vue`) : les deux
/// origines Hosting de l'app et la sienne. Servir l'app sur une autre origine oblige à l'y ajouter et à reconstruire.
library;

export 'lecteur_vue_io.dart'
    if (dart.library.js_interop) 'lecteur_vue_web.dart';

/// Origine du site du lecteur : la seule dont l'app accepte « prêt » et à laquelle elle envoie le rapport.
const lecteurOrigine = 'https://leekwars-ais-prod-lecteur.web.app';

/// Sources du lecteur (dossier `lecteur/` de ce dépôt, public, GPL v3).
const lecteurSources =
    'https://github.com/ChinaFred/Kassleek-HQ/tree/main/lecteur';

/// Canal JavaScript par lequel le lecteur dit « prêt » dans la WebView Android (pas de page parente).
const canalLecteur = 'KassleekHQ';

/// Délai au-delà duquel un lecteur muet est déclaré indisponible.
const lecteurDelai = Duration(seconds: 15);

/// Page du lecteur ; [origine] : seule origine dont il acceptera le rapport.
Uri lecteurUrl(String origine) =>
    Uri.parse('$lecteurOrigine/lecteur.html')
        .replace(queryParameters: {'origin': origine});
