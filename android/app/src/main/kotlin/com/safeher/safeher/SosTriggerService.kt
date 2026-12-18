package com.safeher.safeher

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Build
import android.os.IBinder
import android.os.SystemClock
import android.provider.Settings
import android.support.v4.media.session.MediaSessionCompat
import android.support.v4.media.session.PlaybackStateCompat
import androidx.core.app.NotificationCompat
import androidx.media.VolumeProviderCompat
import kotlin.math.sqrt

/**
 * Foreground service that keeps SafeHer's SOS triggers ready while the app is
 * in the background, closed, or the phone is locked:
 *
 * - **Volume key**: rapid presses of the chosen volume key, received through an
 *   active remote-volume media session (OEM-dependent; verify on a device).
 * - **Power button**: rapid presses turn the screen off and on; each change is
 *   a SCREEN_OFF / SCREEN_ON broadcast, so [POWER_PRESSES] changes inside
 *   [POWER_WINDOW_MS] count as the gesture. Apps cannot read the power key
 *   itself; this is the standard way around that.
 * - **Shake**: three hard shakes inside 1.5 s on the accelerometer.
 *
 * Each trigger opens SafeHer with [MainActivity.EXTRA_SOS_TRIGGER] and the
 * source, and the Dart side starts the SOS. The configuration is saved so
 * [BootReceiver] can re-arm the service after a restart.
 */
class SosTriggerService : Service(), SensorEventListener {

    companion object {
        const val ACTION_ARM = "com.safeher.safeher.ARM"
        const val ACTION_DISARM = "com.safeher.safeher.DISARM"
        const val EXTRA_KEY = "key"            // "volumeUp" | "volumeDown" | null (off)
        const val EXTRA_PRESSES = "presses"    // Int, required rapid volume presses
        const val EXTRA_WINDOW_MS = "windowMs" // Long, volume pattern window
        const val EXTRA_POWER = "power"        // Boolean
        const val EXTRA_SHAKE = "shake"        // Boolean

        private const val PREFS = "safeher_sos_triggers"
        private const val CHANNEL_ID = "safeher_sos_arm"
        private const val ALERT_CHANNEL_ID = "safeher_sos_trigger"
        private const val NOTIFICATION_ID = 7310
        const val TRIGGER_NOTIFICATION_ID = 7312

        // Power: 3 presses = 3 screen changes. Android's own Emergency SOS uses
        // 5 presses and the camera uses 2, so 3 collides with neither.
        private const val POWER_PRESSES = 3
        private const val POWER_WINDOW_MS = 2500L

        private const val SHAKE_G = 2.7f
        private const val SHAKES = 3
        private const val SHAKE_WINDOW_MS = 1500L

        @Volatile
        var armed: Boolean = false
            private set

        /** Re-arms from the saved configuration (used after a reboot). */
        fun startFromSaved(context: Context) {
            val p = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val key = p.getString(EXTRA_KEY, null)
            val power = p.getBoolean(EXTRA_POWER, false)
            val shake = p.getBoolean(EXTRA_SHAKE, false)
            if (key == null && !power && !shake) return
            val intent = Intent(context, SosTriggerService::class.java).apply {
                action = ACTION_ARM
                putExtra(EXTRA_KEY, key)
                putExtra(EXTRA_PRESSES, p.getInt(EXTRA_PRESSES, 3))
                putExtra(EXTRA_WINDOW_MS, p.getLong(EXTRA_WINDOW_MS, 2000L))
                putExtra(EXTRA_POWER, power)
                putExtra(EXTRA_SHAKE, shake)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }
    }

    private var session: MediaSessionCompat? = null
    private var volumeKey: String? = null
    private var requiredPresses: Int = 3
    private var windowMs: Long = 2000L
    private var powerEnabled = false
    private var shakeEnabled = false

    private val pressTimes = ArrayDeque<Long>()
    private val screenTimes = ArrayDeque<Long>()
    private val shakeTimes = ArrayDeque<Long>()
    private var lastShakeHit = 0L
    private var lastTriggerAt = 0L
    private var screenReceiver: BroadcastReceiver? = null
    private var sensors: SensorManager? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_DISARM) {
            save(null, false, false)
            stopArming()
            return START_NOT_STICKY
        }
        if (intent == null) {
            // Restarted by the system after being killed: use the saved setup.
            val p = getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            volumeKey = p.getString(EXTRA_KEY, null)
            requiredPresses = p.getInt(EXTRA_PRESSES, 3)
            windowMs = p.getLong(EXTRA_WINDOW_MS, 2000L)
            powerEnabled = p.getBoolean(EXTRA_POWER, false)
            shakeEnabled = p.getBoolean(EXTRA_SHAKE, false)
        } else {
            volumeKey = intent.getStringExtra(EXTRA_KEY)
                ?.takeIf { it == "volumeUp" || it == "volumeDown" }
            requiredPresses = intent.getIntExtra(EXTRA_PRESSES, 3).coerceIn(2, 8)
            windowMs = intent.getLongExtra(EXTRA_WINDOW_MS, 2000L).coerceIn(800L, 5000L)
            powerEnabled = intent.getBooleanExtra(EXTRA_POWER, false)
            shakeEnabled = intent.getBooleanExtra(EXTRA_SHAKE, false)
            save(volumeKey, powerEnabled, shakeEnabled)
        }
        // startForeground must run first: the service was started as a
        // foreground service and would otherwise crash the app.
        startForegroundSafely()
        if (volumeKey == null && !powerEnabled && !shakeEnabled) {
            stopArming()
            return START_NOT_STICKY
        }
        applyTriggers()
        armed = true
        return START_STICKY
    }

    private fun save(key: String?, power: Boolean, shake: Boolean) {
        getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString(EXTRA_KEY, key)
            .putInt(EXTRA_PRESSES, requiredPresses)
            .putLong(EXTRA_WINDOW_MS, windowMs)
            .putBoolean(EXTRA_POWER, power)
            .putBoolean(EXTRA_SHAKE, shake)
            .apply()
    }

    private fun applyTriggers() {
        // Volume
        if (volumeKey != null && session == null) {
            session = MediaSessionCompat(this, "SafeHerSos").apply {
                setPlaybackState(
                    PlaybackStateCompat.Builder()
                        .setState(PlaybackStateCompat.STATE_PLAYING, 0, 0f)
                        .setActions(0)
                        .build()
                )
                setPlaybackToRemote(volumeProvider)
                isActive = true
            }
        } else if (volumeKey == null) {
            releaseSession()
        }
        pressTimes.clear()

        // Power
        if (powerEnabled && screenReceiver == null) {
            val r = object : BroadcastReceiver() {
                override fun onReceive(context: Context, intent: Intent) {
                    registerScreenChange()
                }
            }
            val filter = IntentFilter().apply {
                addAction(Intent.ACTION_SCREEN_OFF)
                addAction(Intent.ACTION_SCREEN_ON)
            }
            // System broadcasts: registering does not need an export flag.
            registerReceiver(r, filter)
            screenReceiver = r
        } else if (!powerEnabled) {
            unregisterScreen()
        }
        screenTimes.clear()

        // Shake
        val sm = getSystemService(Context.SENSOR_SERVICE) as SensorManager
        sensors = sm
        sm.unregisterListener(this)
        shakeTimes.clear()
        if (shakeEnabled) {
            sm.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)?.let {
                sm.registerListener(this, it, SensorManager.SENSOR_DELAY_GAME)
            }
        }
    }

    private fun releaseSession() {
        session?.apply {
            isActive = false
            release()
        }
        session = null
    }

    private fun unregisterScreen() {
        screenReceiver?.let {
            try {
                unregisterReceiver(it)
            } catch (_: IllegalArgumentException) {
            }
        }
        screenReceiver = null
    }

    private fun stopArming() {
        armed = false
        releaseSession()
        unregisterScreen()
        sensors?.unregisterListener(this)
        pressTimes.clear()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
        stopSelf()
    }

    // --- Volume -------------------------------------------------------------

    private val volumeProvider: VolumeProviderCompat =
        object : VolumeProviderCompat(VOLUME_CONTROL_RELATIVE, 100, 50) {
            override fun onAdjustVolume(direction: Int) {
                val wantUp = volumeKey == "volumeUp"
                val matches = (wantUp && direction > 0) || (!wantUp && direction < 0)
                if (!matches) {
                    if (direction != 0) pressTimes.clear()
                    return
                }
                if (countIn(pressTimes, windowMs, requiredPresses)) fireTrigger("volume")
            }
        }

    // --- Power --------------------------------------------------------------

    private fun registerScreenChange() {
        if (countIn(screenTimes, POWER_WINDOW_MS, POWER_PRESSES)) fireTrigger("power")
    }

    // --- Shake --------------------------------------------------------------

    override fun onSensorChanged(event: SensorEvent) {
        val x = event.values[0]
        val y = event.values[1]
        val z = event.values[2]
        val g = sqrt(x * x + y * y + z * z) / SensorManager.GRAVITY_EARTH
        if (g < SHAKE_G) return
        val now = SystemClock.elapsedRealtime()
        // One physical shake spans several samples; count it once.
        if (now - lastShakeHit < 250L) return
        lastShakeHit = now
        if (countIn(shakeTimes, SHAKE_WINDOW_MS, SHAKES)) fireTrigger("shake")
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

    /** Adds now to [times]; true when [needed] events fall inside [window]. */
    private fun countIn(times: ArrayDeque<Long>, window: Long, needed: Int): Boolean {
        val now = SystemClock.elapsedRealtime()
        while (times.isNotEmpty() && now - times.first() > window) times.removeFirst()
        times.addLast(now)
        if (times.size < needed) return false
        times.clear()
        return true
    }

    // --- Firing -------------------------------------------------------------

    private fun fireTrigger(source: String) {
        val now = SystemClock.elapsedRealtime()
        // Debounce so one long salvo does not fire repeatedly.
        if (now - lastTriggerAt < 3000L) return
        lastTriggerAt = now
        val launch = Intent(this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            putExtra(MainActivity.EXTRA_SOS_TRIGGER, true)
            putExtra(MainActivity.EXTRA_SOS_SOURCE, source)
        }
        // With "display over other apps" granted, Android lets this service
        // open SafeHer straight away, even from the background.
        try {
            startActivity(launch)
        } catch (_: Exception) {
        }
        // Without that permission the start above can be blocked silently, so
        // a full-screen notification also opens SafeHer (on the lock screen it
        // launches directly; otherwise it is one tap).
        if (!canDrawOverlays()) postTriggerNotification(launch)
    }

    private fun canDrawOverlays(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.M || Settings.canDrawOverlays(this)

    private fun postTriggerNotification(launch: Intent) {
        val mgr = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            mgr.getNotificationChannel(ALERT_CHANNEL_ID) == null
        ) {
            mgr.createNotificationChannel(
                NotificationChannel(
                    ALERT_CHANNEL_ID,
                    "SOS started",
                    NotificationManager.IMPORTANCE_HIGH,
                ).apply { description = "Opens SafeHer when an SOS shortcut fires." },
            )
        }
        val pending = PendingIntent.getActivity(
            this,
            1,
            launch,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val n = NotificationCompat.Builder(this, ALERT_CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle("SafeHer SOS")
            .setContentText("Starting your SOS. Tap if SafeHer did not open.")
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setCategory(NotificationCompat.CATEGORY_ALARM)
            .setFullScreenIntent(pending, true)
            .setContentIntent(pending)
            .setAutoCancel(true)
            .build()
        try {
            mgr.notify(TRIGGER_NOTIFICATION_ID, n)
        } catch (_: SecurityException) {
        }
    }

    private fun describe(): String = listOfNotNull(
        if (volumeKey != null) "volume key" else null,
        if (powerEnabled) "power button" else null,
        if (shakeEnabled) "shake" else null,
    ).joinToString(", ").ifEmpty { "off" }

    private fun startForegroundSafely() {
        ensureChannel()
        val tapIntent = Intent(this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        val pending = PendingIntent.getActivity(
            this,
            0,
            tapIntent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val notification: Notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("SafeHer SOS ready")
            .setContentText("SOS shortcuts on: ${describe()}")
            .setSmallIcon(R.drawable.ic_notification)
            .setOngoing(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setContentIntent(pending)
            .build()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val mgr = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (mgr.getNotificationChannel(CHANNEL_ID) == null) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "SOS shortcut",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "Keeps the SOS shortcuts ready in the background."
                setShowBadge(false)
            }
            mgr.createNotificationChannel(channel)
        }
    }

    override fun onDestroy() {
        releaseSession()
        unregisterScreen()
        sensors?.unregisterListener(this)
        armed = false
        super.onDestroy()
    }
}
