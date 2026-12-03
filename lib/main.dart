import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';

import 'firebase_options.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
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
          return snap.data == null ? const LoginPage() : const HomePage();
        },
      ),
    );
  }
}

class LoginPage extends StatelessWidget {
  const LoginPage({super.key});

  Future<void> _signIn(BuildContext context) async {
    try {
      await FirebaseAuth.instance.signInWithPopup(GoogleAuthProvider());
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

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _status = ValueNotifier<String>('');

  Future<void> _ping() async {
    _status.value = 'Appel en cours…';
    try {
      // Force un jeton neuf : un claim posé côté serveur n'apparaît qu'au rafraîchissement du jeton.
      final token = await FirebaseAuth.instance.currentUser?.getIdTokenResult(
        true,
      );
      final isAdmin = token?.claims?['admin'] == true;
      final res = await FirebaseFunctions.instanceFor(region: 'us-central1')
          .httpsCallable('ping')
          .call();
      _status.value = 'Serveur : ${res.data} (admin : $isAdmin)';
    } on FirebaseFunctionsException catch (e) {
      debugPrint('ping échoué : ${e.code} ${e.message}');
      final token = await FirebaseAuth.instance.currentUser?.getIdTokenResult();
      _status.value =
          'Erreur : ${e.code} — ${e.message} (admin dans le jeton : ${token?.claims?['admin'] == true})';
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instance.currentUser;
    return Scaffold(
      appBar: AppBar(
        title: const Text("Kass'leek HQ"),
        actions: [
          IconButton(
            tooltip: 'Se déconnecter',
            icon: const Icon(Icons.logout),
            onPressed: () => FirebaseAuth.instance.signOut(),
          ),
        ],
      ),
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Connecté : ${user?.email ?? '?'}'),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _ping,
              child: const Text('Tester le serveur'),
            ),
            const SizedBox(height: 16),
            ValueListenableBuilder(
              valueListenable: _status,
              builder: (_, s, _) => Text(s),
            ),
          ],
        ),
      ),
    );
  }
}
