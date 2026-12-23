package com.example.track_pro

import android.app.AppOpsManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.Process
import android.provider.Settings
import android.util.TypedValue
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.Button
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import java.security.MessageDigest
import kotlin.math.hypot

class AppLockMonitorService : Service() {

    private val handler = Handler(Looper.getMainLooper())
    private var windowManager: WindowManager? = null
    private var overlayView: View? = null
    private var overlayForPackage: String? = null
    private var unlockedPackageSession: String? = null
    private var lastObservedPackage: String? = null

    private val screenReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                Intent.ACTION_SCREEN_OFF -> {
                    unlockedPackageSession = null
                    unlockedByBiometricPkg = null
                }
            }
        }
    }

    private val monitorTick = object : Runnable {
        override fun run() {
            try {
                checkForegroundApplication()
            } catch (_: Exception) {
            } finally {
                if (isRunning) {
                    handler.postDelayed(this, 350L)
                }
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        isRunning = true
        instance = this
        windowManager = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_USER_PRESENT)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(screenReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(screenReceiver, filter)
        }
        startAsForeground()
        handler.post(monitorTick)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (!canRunMonitoring(this)) {
            removeOverlay()
            stopSelf()
            return START_NOT_STICKY
        }
        startAsForeground()
        return START_STICKY
    }

    override fun onDestroy() {
        isRunning = false
        if (instance === this) instance = null
        handler.removeCallbacks(monitorTick)
        removeOverlay()
        runCatching { unregisterReceiver(screenReceiver) }
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    fun notifyBiometricUnlocked(pkg: String) {
        handler.post {
            unlockedPackageSession = pkg
            unlockedByBiometricPkg = pkg
            removeOverlay()
        }
    }

    private fun startAsForeground() {
        val channelId = "trackpro_applock_channel"
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                channelId,
                "AppLock Protection",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "Monitors protected apps when AppLock is enabled"
                setShowBadge(false)
            }
            nm.createNotificationChannel(channel)
        }
        val launchIntent = Intent(this, MainActivity::class.java)
        val piFlags = PendingIntent.FLAG_UPDATE_CURRENT or
            (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
        val pendingIntent = PendingIntent.getActivity(this, 101, launchIntent, piFlags)

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, channelId)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val notification = builder
            .setContentTitle("AppLock Protection Active")
            .setContentText("Monitoring locked applications in foreground")
            .setSmallIcon(android.R.drawable.ic_lock_lock)
            .setContentIntent(pendingIntent)
            .setOngoing(true)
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

    private fun checkForegroundApplication() {
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        if (!pm.isInteractive) return

        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        if (!prefs.getBoolean(KEY_ENABLED, false)) {
            removeOverlay()
            stopSelf()
            return
        }
        if (!hasUsageAccess(this) || !Settings.canDrawOverlays(this)) {
            removeOverlay()
            return
        }

        val lockedSet = prefs.getStringSet(KEY_LOCKED_PACKAGES, emptySet()) ?: emptySet()
        if (lockedSet.isEmpty()) {
            removeOverlay()
            return
        }

        val foregroundPkg = queryForegroundPackage() ?: return
        if (isExemptSystemPackage(foregroundPkg)) {
            return
        }

        val relockImmediately = prefs.getBoolean(KEY_RELOCK_IMMEDIATELY, true)
        if (foregroundPkg != lastObservedPackage) {
            if (relockImmediately &&
                unlockedPackageSession != null &&
                foregroundPkg != unlockedPackageSession &&
                foregroundPkg != packageName
            ) {
                unlockedPackageSession = null
            }
            lastObservedPackage = foregroundPkg
        }

        if (foregroundPkg == packageName) {
            return
        }

        if (lockedSet.contains(foregroundPkg)) {
            if (unlockedPackageSession == foregroundPkg || unlockedByBiometricPkg == foregroundPkg) {
                unlockedPackageSession = foregroundPkg
                unlockedByBiometricPkg = null
                removeOverlay()
            } else {
                showOverlayFor(foregroundPkg, prefs)
            }
        } else {
            removeOverlay()
        }
    }

    private fun isExemptSystemPackage(pkg: String): Boolean {
        if (pkg == "com.android.systemui" ||
            pkg.contains("permissioncontroller") ||
            pkg == "android"
        ) {
            return true
        }
        val defaultIme = Settings.Secure.getString(contentResolver, Settings.Secure.DEFAULT_INPUT_METHOD)
        if (!defaultIme.isNullOrBlank()) {
            val imePkg = defaultIme.substringBefore('/')
            if (pkg == imePkg) return true
        }
        return false
    }

    private fun queryForegroundPackage(): String? {
        val usm = getSystemService(Context.USAGE_STATS_SERVICE) as? UsageStatsManager ?: return null
        val now = System.currentTimeMillis()
        val events = usm.queryEvents(now - 6000L, now)
        val event = UsageEvents.Event()
        var latestPkg: String? = null
        var latestTimestamp = 0L
        while (events.hasNextEvent()) {
            events.getNextEvent(event)
            if (event.eventType == UsageEvents.Event.ACTIVITY_RESUMED &&
                event.timeStamp >= latestTimestamp &&
                !event.packageName.isNullOrBlank()
            ) {
                latestTimestamp = event.timeStamp
                latestPkg = event.packageName
            }
        }
        if (latestPkg != null) return latestPkg

        // If overlay is already showing, keep current state; otherwise check recent usage window.
        if (overlayView != null) return overlayForPackage
        val stats = usm.queryUsageStats(UsageStatsManager.INTERVAL_DAILY, now - 30_000L, now)
        return stats?.maxByOrNull { it.lastTimeUsed }?.packageName
    }

    private fun showOverlayFor(targetPkg: String, prefs: android.content.SharedPreferences) {
        if (overlayView != null && overlayForPackage == targetPkg) return
        removeOverlay()

        val secretHash = prefs.getString(KEY_SECRET_HASH, "") ?: ""
        val secretSalt = prefs.getString(KEY_SECRET_SALT, "") ?: ""
        if (secretHash.isBlank() || secretSalt.isBlank()) return

        val lockMethod = prefs.getString(KEY_LOCK_METHOD, "pin") ?: "pin"
        val biometricEnabled = prefs.getBoolean(KEY_BIOMETRIC_ENABLED, false)

        val appLabel = runCatching {
            val info = packageManager.getApplicationInfo(targetPkg, 0)
            packageManager.getApplicationLabel(info).toString()
        }.getOrDefault(targetPkg)
        val appIcon = runCatching { packageManager.getApplicationIcon(targetPkg) }.getOrNull()

        val root = object : FrameLayout(this) {
            override fun dispatchKeyEvent(event: KeyEvent?): Boolean {
                if (event?.keyCode == KeyEvent.KEYCODE_BACK && event.action == KeyEvent.ACTION_UP) {
                    navigateToHomeScreen()
                    return true
                }
                return super.dispatchKeyEvent(event)
            }
        }.apply {
            setBackgroundColor(Color.parseColor("#F5070E1E"))
            isFocusable = true
            isFocusableInTouchMode = true
        }

        val container = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            val pad = dp(24)
            setPadding(pad, dp(40), pad, pad)
        }

        val iconView = ImageView(this).apply {
            if (appIcon != null) {
                setImageDrawable(appIcon)
            } else {
                setImageResource(android.R.drawable.ic_lock_lock)
            }
            layoutParams = LinearLayout.LayoutParams(dp(64), dp(64)).apply {
                bottomMargin = dp(12)
            }
        }
        container.addView(iconView)

        val titleView = TextView(this).apply {
            text = appLabel
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 21f)
            typeface = Typeface.DEFAULT_BOLD
            gravity = Gravity.CENTER
        }
        container.addView(titleView)

        val subtitleView = TextView(this).apply {
            text = if (lockMethod == "pattern") {
                "Draw your AppLock pattern to continue"
            } else {
                "Enter your AppLock PIN to continue"
            }
            setTextColor(Color.parseColor("#B4C3DC"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply {
                topMargin = dp(6)
                bottomMargin = dp(18)
            }
        }
        container.addView(subtitleView)

        val errorView = TextView(this).apply {
            text = ""
            setTextColor(Color.parseColor("#FF7B7B"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply {
                bottomMargin = dp(14)
            }
        }
        container.addView(errorView)

        if (lockMethod == "pattern") {
            val patternView = PatternLockCanvasView(this) { pattern ->
                if (pattern.split("-").size < 4) {
                    errorView.text = "Connect at least 4 dots"
                } else if (verifySecret(pattern, secretSalt, secretHash)) {
                    unlockedPackageSession = targetPkg
                    removeOverlay()
                } else {
                    errorView.text = "Incorrect pattern. Try again."
                    AppNotificationHelper.showStatusNotification(
                        context = this,
                        notificationId = 8801,
                        category = "applock",
                        title = "AppLock Security Alert",
                        description = "An incorrect unlock pattern was entered while opening $appLabel.",
                        fileName = appLabel,
                        status = "Blocked unauthorized access",
                        navTarget = "applock",
                    )
                }
            }
            patternView.layoutParams = LinearLayout.LayoutParams(dp(270), dp(270)).apply {
                bottomMargin = dp(18)
            }
            container.addView(patternView)
        } else {
            val enteredPin = StringBuilder()
            val dotsView = TextView(this).apply {
                text = "Enter PIN"
                setTextColor(Color.WHITE)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 22f)
                letterSpacing = 0.25f
                gravity = Gravity.CENTER
                background = GradientDrawable().apply {
                    setColor(Color.parseColor("#1D2B48"))
                    cornerRadius = dp(16).toFloat()
                }
                setPadding(dp(24), dp(12), dp(24), dp(12))
                layoutParams = LinearLayout.LayoutParams(dp(240), LinearLayout.LayoutParams.WRAP_CONTENT).apply {
                    bottomMargin = dp(18)
                }
            }
            container.addView(dotsView)

            fun refreshPinDisplay() {
                dotsView.text = if (enteredPin.isEmpty()) {
                    "Enter PIN"
                } else {
                    "●".repeat(enteredPin.length)
                }
            }

            val keypadRows = listOf(
                listOf("1", "2", "3"),
                listOf("4", "5", "6"),
                listOf("7", "8", "9"),
                listOf("⌫", "0", "✓"),
            )
            for (row in keypadRows) {
                val rowLayout = LinearLayout(this).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER
                }
                for (key in row) {
                    val btn = Button(this).apply {
                        text = key
                        isAllCaps = false
                        setTextColor(Color.WHITE)
                        setTextSize(TypedValue.COMPLEX_UNIT_SP, 20f)
                        background = GradientDrawable().apply {
                            setColor(
                                if (key == "✓") Color.parseColor("#315C9F")
                                else Color.parseColor("#192642"),
                            )
                            cornerRadius = dp(32).toFloat()
                        }
                        layoutParams = LinearLayout.LayoutParams(dp(68), dp(60)).apply {
                            setMargins(dp(8), dp(6), dp(8), dp(6))
                        }
                        setOnClickListener {
                            errorView.text = ""
                            when (key) {
                                "⌫" -> {
                                    if (enteredPin.isNotEmpty()) {
                                        enteredPin.deleteCharAt(enteredPin.length - 1)
                                        refreshPinDisplay()
                                    }
                                }
                                "✓" -> {
                                    if (verifySecret(enteredPin.toString(), secretSalt, secretHash)) {
                                        unlockedPackageSession = targetPkg
                                        removeOverlay()
                                    } else {
                                        enteredPin.clear()
                                        refreshPinDisplay()
                                        errorView.text = "Incorrect PIN. Try again."
                                        AppNotificationHelper.showStatusNotification(
                                            context = this@AppLockMonitorService,
                                            notificationId = 8801,
                                            category = "applock",
                                            title = "AppLock Security Alert",
                                            description = "An incorrect PIN was entered while opening $appLabel.",
                                            fileName = appLabel,
                                            status = "Blocked unauthorized access",
                                            navTarget = "applock",
                                        )
                                    }
                                }
                                else -> {
                                    if (enteredPin.length < 10) {
                                        enteredPin.append(key)
                                        refreshPinDisplay()
                                        if (verifySecret(enteredPin.toString(), secretSalt, secretHash)) {
                                            unlockedPackageSession = targetPkg
                                            removeOverlay()
                                        }
                                    }
                                }
                            }
                        }
                    }
                    rowLayout.addView(btn)
                }
                container.addView(rowLayout)
            }
        }

        val actionsRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply {
                topMargin = dp(12)
            }
        }

        if (biometricEnabled && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val bioBtn = Button(this).apply {
                text = "Biometric"
                isAllCaps = false
                setTextColor(Color.WHITE)
                background = GradientDrawable().apply {
                    setColor(Color.parseColor("#2A4D87"))
                    cornerRadius = dp(20).toFloat()
                }
                setPadding(dp(18), dp(8), dp(18), dp(8))
                layoutParams = LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                ).apply {
                    rightMargin = dp(12)
                }
                setOnClickListener {
                    launchBiometricPrompt(targetPkg, appLabel)
                }
            }
            actionsRow.addView(bioBtn)
        }

        val exitBtn = Button(this).apply {
            text = "Exit to Home"
            isAllCaps = false
            setTextColor(Color.parseColor("#C7D4EC"))
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#1D273B"))
                cornerRadius = dp(20).toFloat()
            }
            setPadding(dp(18), dp(8), dp(18), dp(8))
            setOnClickListener {
                navigateToHomeScreen()
            }
        }
        actionsRow.addView(exitBtn)
        container.addView(actionsRow)

        val frameLp = FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.WRAP_CONTENT,
            Gravity.CENTER,
        )
        root.addView(container, frameLp)

        val windowType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            @Suppress("DEPRECATION")
            WindowManager.LayoutParams.TYPE_PHONE
        }
        val params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.MATCH_PARENT,
            windowType,
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON,
            PixelFormat.TRANSLUCENT,
        )
        runCatching {
            windowManager?.addView(root, params)
            overlayView = root
            overlayForPackage = targetPkg
            root.requestFocus()
        }
    }

    private fun launchBiometricPrompt(targetPkg: String, appLabel: String) {
        val intent = Intent(this, AppLockBiometricActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            putExtra("target_package", targetPkg)
            putExtra("app_label", appLabel)
        }
        runCatching { startActivity(intent) }
    }

    private fun navigateToHomeScreen() {
        removeOverlay()
        val home = Intent(Intent.ACTION_MAIN).apply {
            addCategory(Intent.CATEGORY_HOME)
            flags = Intent.FLAG_ACTIVITY_NEW_TASK
        }
        runCatching { startActivity(home) }
    }

    private fun removeOverlay() {
        val current = overlayView
        overlayView = null
        overlayForPackage = null
        if (current != null) {
            runCatching { windowManager?.removeViewImmediate(current) }
        }
    }

    private fun dp(value: Int): Int =
        TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP,
            value.toFloat(),
            resources.displayMetrics,
        ).toInt()

    companion object {
        const val PREFS_NAME = "trackpro_applock_prefs"
        const val KEY_ENABLED = "enabled"
        const val KEY_LOCK_METHOD = "lock_method"
        const val KEY_SECRET_HASH = "secret_hash"
        const val KEY_SECRET_SALT = "secret_salt"
        const val KEY_BIOMETRIC_ENABLED = "biometric_enabled"
        const val KEY_RELOCK_IMMEDIATELY = "relock_immediately"
        const val KEY_LOCKED_PACKAGES = "locked_packages"
        private const val NOTIFICATION_ID = 4421

        @Volatile
        var isRunning: Boolean = false

        @Volatile
        var instance: AppLockMonitorService? = null

        @Volatile
        var unlockedByBiometricPkg: String? = null

        fun hasUsageAccess(context: Context): Boolean {
            val appOps = context.getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
            val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                appOps.unsafeCheckOpNoThrow(
                    AppOpsManager.OPSTR_GET_USAGE_STATS,
                    Process.myUid(),
                    context.packageName,
                )
            } else {
                @Suppress("DEPRECATION")
                appOps.checkOpNoThrow(
                    AppOpsManager.OPSTR_GET_USAGE_STATS,
                    Process.myUid(),
                    context.packageName,
                )
            }
            return mode == AppOpsManager.MODE_ALLOWED
        }

        fun canRunMonitoring(context: Context): Boolean {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val enabled = prefs.getBoolean(KEY_ENABLED, false)
            val hash = prefs.getString(KEY_SECRET_HASH, "") ?: ""
            return enabled && hash.isNotBlank() && hasUsageAccess(context) && Settings.canDrawOverlays(context)
        }

        fun verifySecret(secret: String, salt: String, expectedHex: String): Boolean {
            val digest = MessageDigest.getInstance("SHA-256")
                .digest("$salt:$secret".toByteArray(Charsets.UTF_8))
            val actualHex = digest.joinToString("") { "%02x".format(it) }
            if (actualHex.length != expectedHex.length) return false
            var diff = 0
            for (i in actualHex.indices) {
                diff = diff or (actualHex[i].code xor expectedHex[i].code)
            }
            return diff == 0
        }

        fun syncServiceState(context: Context) {
            if (canRunMonitoring(context)) {
                val intent = Intent(context, AppLockMonitorService::class.java)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } else {
                context.stopService(Intent(context, AppLockMonitorService::class.java))
            }
        }
    }
}

private class PatternLockCanvasView(
    context: Context,
    private val onPatternCompleted: (String) -> Unit,
) : View(context) {

    private val selectedNodes = mutableListOf<Int>()
    private var currentX = 0f
    private var currentY = 0f
    private var tracking = false

    private val dotPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.parseColor("#5C749E")
        style = Paint.Style.FILL
    }
    private val activeDotPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.parseColor("#6EA8FE")
        style = Paint.Style.FILL
    }
    private val ringPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.parseColor("#336EA8FE")
        style = Paint.Style.FILL
    }
    private val linePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.parseColor("#6EA8FE")
        style = Paint.Style.STROKE
        strokeWidth = 10f
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }

    private fun nodeCenter(index: Int): Pair<Float, Float> {
        val row = index / 3
        val col = index % 3
        val cellW = width / 3f
        val cellH = height / 3f
        return Pair(col * cellW + cellW / 2f, row * cellH + cellH / 2f)
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        if (selectedNodes.isNotEmpty()) {
            for (i in 0 until selectedNodes.size - 1) {
                val (x1, y1) = nodeCenter(selectedNodes[i])
                val (x2, y2) = nodeCenter(selectedNodes[i + 1])
                canvas.drawLine(x1, y1, x2, y2, linePaint)
            }
            if (tracking) {
                val (lx, ly) = nodeCenter(selectedNodes.last())
                canvas.drawLine(lx, ly, currentX, currentY, linePaint)
            }
        }
        val hitR = (width.coerceAtMost(height) / 11f)
        for (i in 0 until 9) {
            val (cx, cy) = nodeCenter(i)
            if (selectedNodes.contains(i)) {
                canvas.drawCircle(cx, cy, hitR * 1.15f, ringPaint)
                canvas.drawCircle(cx, cy, hitR * 0.48f, activeDotPaint)
            } else {
                canvas.drawCircle(cx, cy, hitR * 0.36f, dotPaint)
            }
        }
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                selectedNodes.clear()
                tracking = true
                currentX = event.x
                currentY = event.y
                checkHit(event.x, event.y)
                invalidate()
                return true
            }
            MotionEvent.ACTION_MOVE -> {
                currentX = event.x
                currentY = event.y
                checkHit(event.x, event.y)
                invalidate()
                return true
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                tracking = false
                if (selectedNodes.isNotEmpty()) {
                    val pattern = selectedNodes.joinToString("-")
                    onPatternCompleted(pattern)
                    selectedNodes.clear()
                }
                invalidate()
                return true
            }
        }
        return super.onTouchEvent(event)
    }

    private fun checkHit(x: Float, y: Float) {
        val threshold = (width.coerceAtMost(height) / 7.5f)
        for (i in 0 until 9) {
            if (selectedNodes.contains(i)) continue
            val (cx, cy) = nodeCenter(i)
            if (hypot(x - cx, y - cy) <= threshold) {
                if (selectedNodes.isNotEmpty()) {
                    val last = selectedNodes.last()
                    val mid = intermediateDot(last, i)
                    if (mid != null && !selectedNodes.contains(mid)) {
                        selectedNodes.add(mid)
                    }
                }
                selectedNodes.add(i)
                break
            }
        }
    }

    private fun intermediateDot(a: Int, b: Int): Int? {
        val r1 = a / 3
        val c1 = a % 3
        val r2 = b / 3
        val c2 = b % 3
        if ((r1 + r2) % 2 == 0 && (c1 + c2) % 2 == 0) {
            return ((r1 + r2) / 2) * 3 + ((c1 + c2) / 2)
        }
        return null
    }
}
