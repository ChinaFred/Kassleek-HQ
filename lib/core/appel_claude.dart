import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/widgets.dart';

/// Appel à Claude en cours côté serveur, lu dans son marqueur `users/{uid}/claudeRuns/{cle}` (`functions/src/claudeRun.ts`).
/// Clés : `advise-{leekId}`, `advice-{adviceId}`, `review-{leekId}`, `stats-explain`, `stats-new`, `stats-{threadId}`,
/// `speech-{leekId}-{tableau}`. L'écran qui revient pendant l'appel désactive son bouton (« Claude travaille encore… ») ;
/// le résultat, rangé par le serveur, s'affiche à son arrivée.
class AppelClaude {
  const AppelClaude({
    required this.label,
    required this.until,
    this.threadId,
    this.question,
  });

  /// Objet de l'appel (« ce fil », « la revue de X »…).
  final String label;

  /// Échéance du marqueur : délai de la Function et marge ; au-delà, il est orphelin et ne bloque plus.
  final DateTime until;

  /// Premier appel d'un fil de questions (`stats-new`) : fil à venir et question posée.
  final String? threadId;
  final String? question;
}

/// Marqueur `data` encore en cours à l'instant `now`, sinon null (absent, sans échéance lisible, ou échu).
AppelClaude? appelEnCours(Map<String, dynamic>? data, DateTime now) {
  final until = data?['until'];
  if (until is! num) return null;
  final fin = DateTime.fromMillisecondsSinceEpoch(until.toInt());
  if (!fin.isAfter(now)) return null;
  return AppelClaude(
    label: '${data!['label'] ?? ''}',
    until: fin,
    threadId: data['threadId'] is String ? data['threadId'] as String : null,
    question: data['question'] is String ? data['question'] as String : null,
  );
}

/// Suit le marqueur `cle` de l'utilisateur connecté : l'appel en cours, ou null. Passe à null à l'échéance même si le
/// marqueur orphelin reste rangé. Une lecture en échec est journalisée et rendue comme erreur du flux.
Stream<AppelClaude?> suivreAppelClaude(String cle) {
  final uid = FirebaseAuth.instance.currentUser?.uid;
  if (uid == null) return Stream.value(null);
  final doc = FirebaseFirestore.instance.doc('users/$uid/claudeRuns/$cle');
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? sub;
  Timer? echeance;
  late final StreamController<AppelClaude?> c;
  c = StreamController<AppelClaude?>(
    onListen: () {
      sub = doc.snapshots().listen(
        (s) {
          echeance?.cancel();
          final a = appelEnCours(s.data(), DateTime.now());
          c.add(a);
          if (a != null) {
            echeance = Timer(
              a.until.difference(DateTime.now()),
              () => c.add(null),
            );
          }
        },
        onError: (Object e, StackTrace s) {
          debugPrint('Marqueur Claude $cle illisible : $e');
          c.addError(e, s);
        },
      );
    },
    onCancel: () {
      echeance?.cancel();
      return sub?.cancel();
    },
  );
  return c.stream;
}

/// Construit son enfant avec l'appel en cours sur `cle` (null : aucun). Le flux est gardé d'un rendu à l'autre et
/// recréé si la clé change. Marqueur illisible : bouton laissé actif (le serveur refuse un second appel sans le facturer).
class SuiviAppelClaude extends StatefulWidget {
  const SuiviAppelClaude({super.key, required this.cle, required this.builder});
  final String cle;
  final Widget Function(BuildContext context, AppelClaude? appel) builder;

  @override
  State<SuiviAppelClaude> createState() => _SuiviAppelClaudeState();
}

class _SuiviAppelClaudeState extends State<SuiviAppelClaude> {
  late Stream<AppelClaude?> _flux = suivreAppelClaude(widget.cle);

  @override
  void didUpdateWidget(SuiviAppelClaude old) {
    super.didUpdateWidget(old);
    if (old.cle != widget.cle) _flux = suivreAppelClaude(widget.cle);
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<AppelClaude?>(
    stream: _flux,
    builder: (context, snap) =>
        widget.builder(context, snap.hasError ? null : snap.data),
  );
}
