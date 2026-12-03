import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

/// Documents de l'utilisateur connecté dans une collection : chacun ne lit que son espace (règles Firestore).
Query<Map<String, dynamic>> mine(String collection) => FirebaseFirestore
    .instance
    .collection(collection)
    .where('ownerUid', isEqualTo: FirebaseAuth.instance.currentUser?.uid);
