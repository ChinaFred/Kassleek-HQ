import 'package:material_ui/material_ui.dart';

/// Une icône par usage : un écran ne choisit pas la sienne, il nomme l'usage.
abstract final class HqIcons {
  /// Onglet Stats (réservée à l'onglet).
  static const ongletStats = Icons.insights;
  static const ongletStatsContour = Icons.insights_outlined;

  /// Analyse d'un combat, tour par tour (calcul de HQ, gratuit).
  static const analyseCombat = Icons.fact_check_outlined;

  /// Bilan des 50 derniers combats (calcul de HQ, gratuit).
  static const bilanCombats = Icons.query_stats;

  /// Évolution des versions.
  static const evolutionVersions = Icons.timeline;

  /// Relever les combats, relire Leek Wars.
  static const actualiser = Icons.sync;

  /// Refaire une analyse déjà rangée.
  static const reanalyser = Icons.replay;

  /// Réessayer après une erreur (réservée à cet usage).
  static const reessayer = Icons.refresh;

  /// Tout appel à Claude (facturé).
  static const claude = Icons.auto_awesome;

  /// Ligne de navigation « Recommandations ».
  static const recommandations = Icons.tips_and_updates_outlined;

  /// Voir sur Leek Wars.
  static const voirSurLeekWars = Icons.open_in_new;

  /// Voir le combat dans le lecteur officiel de Leek Wars, dans HQ.
  static const voirCombat = Icons.smart_display_outlined;

  /// Voir sur GitHub (run du workflow de déploiement).
  static const voirSurGithub = Icons.open_in_new;

  /// Vérifier sur Leek Wars ce que le site annonce (lecture, sans écriture).
  static const verifierEnLigne = Icons.fact_check;

  /// Redéployer une version déjà publiée, relancer un déploiement.
  static const redeployer = Icons.history;

  /// Ouvrir un ticket.
  static const ticket = Icons.send;

  /// Résultat nul.
  static const nul = Icons.remove;

  /// Équiper un objet sur un poireau.
  static const equiper = Icons.add_task;

  /// Objet porté par le poireau (état, pas une action).
  static const equipe = Icons.check_circle_outline;

  /// Objet rangé dans l'inventaire du compte (état).
  static const inventaire = Icons.inventory_2_outlined;

  /// Préparer une répartition du capital (rien n'est dépensé).
  static const preparerCapital = Icons.playlist_add;

  /// Rejouer un combat solo en défi (même seed, même côté, même adversaire).
  static const rejouerEnDefi = Icons.restart_alt;

  /// Comparer les décisions d'un combat avec la version actuelle de l'IA (rejeu calculé, gratuit).
  static const comparerVersion = Icons.compare_arrows;
}
