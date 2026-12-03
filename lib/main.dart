import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:material_ui/material_ui.dart';

import 'features/equipe/comptes_page.dart';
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
      home: StreamBuilder<User?>(
        stream: FirebaseAuth.instance.authStateChanges(),
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.waiting) {
            return const Scaffold(
              body: Center(child: CircularProgressIndicator()),
            );
          }
          final user = snap.data;
          return user == null ? const LoginPage() : AccessGate(user: user);
        },
      ),
    );
  }
}

class LoginPage extends StatelessWidget {
  const LoginPage({super.key});

  Future<void> _signIn(BuildContext context) async {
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
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: FilledButton(
          onPressed: () => _signIn(context),
          child: const Text('Se connecter avec Google'),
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
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        if (tokenSnap.data!.claims?['admin'] == true) {
          return const ComptesPage(isAdmin: true);
        }
        final email = (user.email ?? '').toLowerCase();
        return StreamBuilder(
          stream: FirebaseFirestore.instance.doc('members/$email').snapshots(),
          builder: (context, snap) {
            if (snap.hasError) {
              return _Message('Accès non vérifiable : ${snap.error}');
            }
            if (!snap.hasData) {
              return const Scaffold(
                body: Center(child: CircularProgressIndicator()),
              );
            }
            if (snap.data!.exists && user.emailVerified) {
              return const ComptesPage(isAdmin: false);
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
