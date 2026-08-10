package com.geosocial.geo_social

import com.patina.map.MapTexture
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    // Retained for the FlutterEngine's lifetime; owns the map's texture/engine/lifecycle
    // channel (see MapTexture's class doc). Dart tears down the native engine itself via
    // the "dispose" channel method when its MapView widget disposes.
    private lateinit var mapTexture: MapTexture

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        mapTexture = MapTexture(flutterEngine.renderer, flutterEngine.dartExecutor.binaryMessenger)
    }
}
