import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:material_ui/material_ui.dart';

import 'accueil.dart';
import 'core/etats.dart';
import 'core/theme.dart';
import 'firebase_options.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  if (!kIsWeb) {
    await GoogleSignIn.instance.initialize(
      serverClientId: DefaultFirebaseOptions.googleServerClientId,
    );
  }
  runApp(const KassleekApp());
}

class KassleekApp extends StatelessWidget {
  const KassleekApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: "Kass'leek HQ",
      theme: lwLightTheme,
      darkTheme: lwDarkTheme,
      themeMode: ThemeMode.system,
      home: StreamBuilder<User?>(
        stream: FirebaseAuth.instance.authStateChanges(),
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.waiting) {
            return const Scaffold(body: EtatChargement());
          }
          final user = snap.data;
          return user == null ? const LoginPage() : AccessGate(user: user);
        },
      ),
    );
  }
}

/// Page de connexion : nom et rôle de l'app, ce qu'elle permet, connexion Google (accès sur invitation).
class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  bool _busy = false;

  Future<void> _signIn(BuildContext context) async {
    setState(() => _busy = true);
    try {
      if (kIsWeb) {
        await FirebaseAuth.instance.signInWithPopup(
          GoogleAuthProvider()
            ..setCustomParameters({'prompt': 'select_account'}),
        );
      } else {
        final account = await GoogleSignIn.instance.authenticate();
        final idToken = account.authentication.idToken;
        if (idToken == null) {
          throw FirebaseAuthException(
            code: 'google-no-id-token',
            message: "Google n'a pas rendu de jeton d'identité.",
          );
        }
        await FirebaseAuth.instance.signInWithCredential(
          GoogleAuthProvider.credential(idToken: idToken),
        );
      }
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled) return;
      debugPrint('Connexion Google échouée : ${e.code.name}');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Connexion échouée : ${e.code.name}')),
        );
      }
    } on FirebaseAuthException catch (e) {
      debugPrint('Connexion échouée : ${e.code}');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Connexion échouée : ${e.code}')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    Widget point(IconData icon, String text) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Icon(icon, size: 20, color: scheme.primary),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: theme.textTheme.bodyMedium)),
        ],
      ),
    );
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 32, 24, 24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(
                        child: Container(
                          width: 72,
                          height: 72,
                          decoration: BoxDecoration(
                            color: scheme.primaryContainer,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.eco,
                            size: 40,
                            color: scheme.onPrimaryContainer,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        "Kass'leek HQ",
                        textAlign: TextAlign.center,
                        style: theme.textTheme.headlineMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Le QG de tes poireaux Leek Wars',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 24),
                      point(
                        Icons.groups_outlined,
                        'Tous tes comptes et tes poireaux au même endroit',
                      ),
                      point(
                        Icons.shield_outlined,
                        'Équipement, capital et achats sans ouvrir le site',
                      ),
                      point(
                        Icons.sports_kabaddi_outlined,
                        'Combats, statistiques et évolution des versions',
                      ),
                      point(
                        Icons.tips_and_updates_outlined,
                        'Conseils de Claude et réglages de ton IA',
                      ),
                      const SizedBox(height: 24),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(48),
                        ),
                        onPressed: _busy ? null : () => _signIn(context),
                        icon: _busy
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.login),
                        label: Text(
                          _busy ? 'Connexion…' : 'Se connecter avec Google',
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Accès sur invitation : demande à l\'administrateur de t\'ajouter.',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Ouvre l'app à l'administrateur et aux membres invités ; les autres voient un refus explicite.
class AccessGate extends StatelessWidget {
  const AccessGate({super.key, required this.user});

  final User user;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      key: ValueKey(user.uid),
      future: user.getIdTokenResult(true),
      builder: (context, tokenSnap) {
        if (tokenSnap.hasError) {
          return _Message('Connexion impossible : ${tokenSnap.error}');
        }
        if (!tokenSnap.hasData) {
          return const Scaffold(body: EtatChargement());
        }
        if (tokenSnap.data!.claims?['admin'] == true) {
          return const Accueil();
        }
        final email = (user.email ?? '').toLowerCase();
        return StreamBuilder(
          stream: FirebaseFirestore.instance.doc('members/$email').snapshots(),
          builder: (context, snap) {
            if (snap.hasError) {
              return _Message('Accès non vérifiable : ${snap.error}');
            }
            if (!snap.hasData) {
              return const Scaffold(body: EtatChargement());
            }
            if (snap.data!.exists && user.emailVerified) {
              return const Accueil();
            }
            return _Message(
              'Accès non autorisé pour $email. Demande à l\'administrateur de t\'inviter.',
            );
          },
        );
      },
    );
  }
}

class _Message extends StatelessWidget {
  const _Message(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(text, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              OutlinedButton(
                onPressed: () => FirebaseAuth.instance.signOut(),
                child: const Text('Changer de compte'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
