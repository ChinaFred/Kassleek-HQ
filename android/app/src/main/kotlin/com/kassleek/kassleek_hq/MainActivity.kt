package com.kassleek.kassleek_hq

import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var misesAJour: MisesAJour? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        misesAJour = MisesAJour(this).also { it.brancher(flutterEngine.dartExecutor.binaryMessenger) }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Lancement neuf : l'APK d'une mise à jour précédente n'a plus d'usage.
        if (savedInstanceState == null) misesAJour?.viderMisesAJour()
    }

    override fun onDestroy() {
        misesAJour?.fermer()
        super.onDestroy()
    }
}
