package io.github.bayraminadresi.grab

import android.app.Application
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor

/**
 * Starts the Flutter engine once, for the whole process, instead of once per
 * screen. The download code runs in this engine, so closing the screen (or
 * swiping the app away) does not stop downloads while the foreground service
 * keeps the process alive.
 */
class App : Application() {
    lateinit var engine: FlutterEngine
        private set
    lateinit var bridge: Bridge
        private set

    override fun onCreate() {
        super.onCreate()
        engine = FlutterEngine(this)
        bridge = Bridge(this, engine)
        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        FlutterEngineCache.getInstance().put(ENGINE_ID, engine)
    }

    companion object {
        const val ENGINE_ID = "main"
    }
}
