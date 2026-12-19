package io.github.bayraminadresi.grab

import android.app.Application
import android.app.NotificationManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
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

        // A progress notice left by a process that was killed (a crash, an
        // update): nothing runs any more, so take it away.
        if (!DownloadService.running) getSystemService(NotificationManager::class.java).cancel(1)

        watchNetwork()
    }

    /** Tell Dart when the internet works again, so stopped downloads go on. */
    private fun watchNetwork() {
        val cm = getSystemService(ConnectivityManager::class.java) ?: return
        try {
            cm.registerDefaultNetworkCallback(object : ConnectivityManager.NetworkCallback() {
                private var online = true

                override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                    val ok = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
                        caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
                    if (ok && !online) bridge.send("online")
                    online = ok
                }

                override fun onLost(network: Network) {
                    online = false
                }
            })
        } catch (_: Exception) {
            // Without the callback the 20-second retries still resume downloads.
        }
    }

    companion object {
        const val ENGINE_ID = "main"
    }
}
