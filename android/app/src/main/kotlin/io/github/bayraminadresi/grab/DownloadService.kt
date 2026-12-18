package io.github.bayraminadresi.grab

import android.app.ForegroundServiceStartNotAllowedException
import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.IBinder
import android.os.PowerManager

/**
 * Foreground service: while downloads run, Android must not freeze or kill
 * the app, and the screen may turn off. The service shows the progress
 * notification and holds a CPU and a Wi-Fi lock. It does no downloading
 * itself; the Dart code in App's engine does.
 */
class DownloadService : Service() {
    private var wake: PowerManager.WakeLock? = null
    private var wifi: WifiManager.WifiLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        running = true
        wake = getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Grab:download")
            .apply { setReferenceCounted(false); acquire(6 * 60 * 60 * 1000L) }
        @Suppress("DEPRECATION")
        wifi = (applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager)
            .createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "Grab:download")
            .apply { setReferenceCounted(false); acquire() }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_PAUSE_ALL) {
            (application as App).bridge.send("pauseAll")
            return START_NOT_STICKY
        }
        startForeground(ID, build(this), ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        return START_NOT_STICKY
    }

    // Android 15+ allows a data-sync service about 6 hours a day.
    override fun onTimeout(startId: Int, fgsType: Int) {
        (application as App).bridge.send("timeout")
        stopSelf()
    }

    override fun onDestroy() {
        running = false
        wake?.release()
        wifi?.release()
        super.onDestroy()
    }

    companion object {
        private const val ID = 1
        private const val ACTION_PAUSE_ALL = "pause_all"
        @Volatile var running = false

        private var title = ""
        private var text = ""
        private var percent = -1
        private var pauseLabel = "Pause"

        fun build(ctx: Context): Notification {
            Notifications.channels(ctx)
            val pause = PendingIntent.getService(
                ctx,
                1,
                Intent(ctx, DownloadService::class.java).setAction(ACTION_PAUSE_ALL),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            return Notification.Builder(ctx, Notifications.CH_PROGRESS)
                .setSmallIcon(R.drawable.ic_stat_download)
                .setContentTitle(title)
                .setContentText(text)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setProgress(100, percent.coerceIn(0, 100), percent < 0)
                .setContentIntent(Notifications.openAppIntent(ctx))
                .addAction(Notification.Action.Builder(null, pauseLabel, pause).build())
                .build()
        }

        fun show(ctx: Context, t: String, x: String, p: Int, pause: String) {
            title = t
            text = x
            percent = p
            pauseLabel = pause
            if (running) {
                ctx.getSystemService(NotificationManager::class.java).notify(ID, build(ctx))
                return
            }
            try {
                ctx.startForegroundService(Intent(ctx, DownloadService::class.java))
            } catch (e: ForegroundServiceStartNotAllowedException) {
                // The app is in the background; downloads go on while Android lets them.
            } catch (e: IllegalStateException) {
            }
        }

        fun hide(ctx: Context) {
            if (running) ctx.stopService(Intent(ctx, DownloadService::class.java))
        }
    }
}
