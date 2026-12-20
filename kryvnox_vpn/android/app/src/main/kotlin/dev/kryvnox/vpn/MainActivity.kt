package dev.kryvnox.vpn

import android.app.Activity
import android.content.Intent
import android.net.VpnService
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ResultReceiver
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "dev.kryvnox.vpn/vpn"
        private const val VPN_PERMISSION_REQUEST = 41021
        private val statsExecutor = Executors.newSingleThreadExecutor()
    }

    private var pendingResult: MethodChannel.Result? = null
    private var pendingConfig: String? = null
    private var pendingShortcutAction: String? = null

    /** Action requested by a home-screen shortcut, consumed by Dart. */
    fun takeShortcutAction(): String? {
        val action = pendingShortcutAction
        pendingShortcutAction = null
        return action
    }

    /** Launchable user apps for the split-tunnel picker. */
    private fun listLaunchableApps(): List<Map<String, String>> {
        val pm = packageManager
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val resolveInfos = pm.queryIntentActivities(intent, 0)
        return resolveInfos
            .sortedBy { it.loadLabel(pm).toString().lowercase() }
            .map { info ->
                mapOf(
                    "package" to info.activityInfo.packageName,
                    "label" to info.loadLabel(pm).toString(),
                )
            }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Home-screen shortcut entry point: forward the requested action so
        // Dart can run its normal connect/disconnect flow.
        pendingShortcutAction = when (intent?.action) {
            "dev.kryvnox.vpn.SHORTCUT_CONNECT" -> "connect"
            "dev.kryvnox.vpn.SHORTCUT_DISCONNECT" -> "disconnect"
            else -> null
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "prepare" -> prepareVpn(result)
                    "start" -> {
                        val config = call.argument<String>("config")
                        val engine = call.argument<String>("engine")
                            ?: KryvnoxVpnService.ENGINE_WIREGUARD
                        val killSwitch = call.argument<Boolean>("killSwitch") ?: true
                        val ipv6Block = call.argument<Boolean>("ipv6Block") ?: true
                        val doh = call.argument<Boolean>("doh") ?: true
                        if (config.isNullOrBlank()) {
                            result.error("INVALID_CONFIG", "Tunnel config is required", null)
                        } else if (engine != KryvnoxVpnService.ENGINE_WIREGUARD &&
                            engine != KryvnoxVpnService.ENGINE_SINGBOX) {
                            result.error("INVALID_ENGINE", "Unsupported tunnel engine", null)
                        } else {
                            startVpn(config, engine, killSwitch, ipv6Block, doh, result)
                        }
                    }
                    "stop" -> stopVpn(result)
                    "rotateGateway" -> {
                        val config = call.argument<String>("config")
                        if (config.isNullOrBlank()) {
                            result.error(
                                "INVALID_CONFIG",
                                "Replacement gateway config is required",
                                null
                            )
                        } else {
                            rotateGateway(config, result)
                        }
                    }
                    "trafficStats" -> {
                        statsExecutor.execute {
                            try {
                                val stats = KryvnoxVpnService.readTrafficStats()
                                runOnUiThread { result.success(stats) }
                            } catch (error: Exception) {
                                runOnUiThread {
                                    result.error(
                                        "TRAFFIC_STATS_UNAVAILABLE",
                                        error.message,
                                        null
                                    )
                                }
                            }
                        }
                    }
                    "singboxStatus" -> {
                        val status = if (KryvnoxVpnService.isSingBoxUp()) "RUNNING" else "STOPPED"
                        result.success(status)
                    }
                    "setNetworkBypass" -> {
                        val bypass = call.argument<Boolean>("bypass") ?: false
                        statsExecutor.execute {
                            try {
                                KryvnoxVpnService.setNetworkBypass(this@MainActivity, bypass)
                                runOnUiThread { result.success(null) }
                            } catch (error: Exception) {
                                runOnUiThread {
                                    result.error(
                                        "NETWORK_BYPASS_FAILED",
                                        error.message,
                                        null
                                    )
                                }
                            }
                        }
                    }
                    "isPrepared" -> result.success(VpnService.prepare(this) == null)
                    "setKillSwitch" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        statsExecutor.execute {
                            try {
                                KryvnoxVpnService.setKillSwitch(enabled)
                                runOnUiThread { result.success(null) }
                            } catch (error: Exception) {
                                runOnUiThread {
                                    result.error(
                                        "KILL_SWITCH_FAILED",
                                        error.message,
                                        null
                                    )
                                }
                            }
                        }
                    }
                    "clearMemoryCache" -> {
                        statsExecutor.execute {
                            try {
                                KryvnoxVpnService.clearMemoryCache()
                                runOnUiThread { result.success(null) }
                            } catch (error: Exception) {
                                runOnUiThread {
                                    result.error(
                                        "MEMORY_CLEAN_FAILED",
                                        error.message,
                                        null
                                    )
                                }
                            }
                        }
                    }
                    "clearAppData" -> {
                        statsExecutor.execute {
                            try {
                                KryvnoxVpnService.clearAppData(this@MainActivity)
                                runOnUiThread { result.success(null) }
                            } catch (error: Exception) {
                                runOnUiThread {
                                    result.error(
                                        "CLEAR_DATA_FAILED",
                                        error.message,
                                        null
                                    )
                                }
                            }
                        }
                    }
                    "saveBootBundle" -> {
                        // Persists the auto-connect bundle in a Java-readable
                        // envelope so BootReceiver can restore the tunnel.
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        val bundle = call.argument<String>("bundle")
                        statsExecutor.execute {
                            try {
                                BootAutoConnect.save(
                                    this@MainActivity, enabled, bundle
                                )
                                runOnUiThread { result.success(null) }
                            } catch (error: Exception) {
                                runOnUiThread {
                                    result.error(
                                        "BOOT_BUNDLE_FAILED",
                                        error.message,
                                        null
                                    )
                                }
                            }
                        }
                    }
                    "setSplitTunnel" -> {
                        val bypass = call.argument<List<String>>("bypass")
                            ?: emptyList()
                        val only = call.argument<List<String>>("only")
                            ?: emptyList()
                        statsExecutor.execute {
                            try {
                                KryvnoxVpnService.setSplitTunnel(bypass, only)
                                runOnUiThread { result.success(null) }
                            } catch (error: Exception) {
                                runOnUiThread {
                                    result.error(
                                        "SPLIT_TUNNEL_FAILED",
                                        error.message,
                                        null
                                    )
                                }
                            }
                        }
                    }
                    "getInstalledApps" -> {
                        statsExecutor.execute {
                            try {
                                val apps = listLaunchableApps()
                                runOnUiThread { result.success(apps) }
                            } catch (error: Exception) {
                                runOnUiThread {
                                    result.error(
                                        "APP_LIST_FAILED",
                                        error.message,
                                        null
                                    )
                                }
                            }
                        }
                    }
                    "protectMasterKey" -> {
                        val value = call.argument<String>("value")
                        if (value.isNullOrEmpty()) {
                            result.error("INVALID_KEY", "Master key value is required", null)
                        } else {
                            statsExecutor.execute {
                                try {
                                    val wrapped = keystoreProtect(value)
                                    runOnUiThread { result.success(wrapped) }
                                } catch (error: Exception) {
                                    runOnUiThread {
                                        result.error("KEYSTORE_PROTECT_FAILED", error.message, null)
                                    }
                                }
                            }
                        }
                    }
                    "unprotectMasterKey" -> {
                        val wrapped = call.argument<String>("value")
                        if (wrapped.isNullOrEmpty()) {
                            result.error("INVALID_KEY", "Wrapped key value is required", null)
                        } else {
                            statsExecutor.execute {
                                try {
                                    val plain = keystoreUnprotect(wrapped)
                                    runOnUiThread { result.success(plain) }
                                } catch (error: Exception) {
                                    runOnUiThread {
                                        result.error("KEYSTORE_UNPROTECT_FAILED", error.message, null)
                                    }
                                }
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun prepareVpn(result: MethodChannel.Result) {
        val intent = VpnService.prepare(this)
        if (intent == null) {
            result.success(true)
            return
        }
        // Complete any superseded permission request so Flutter's caller
        // doesn't hang forever waiting on a dropped MethodChannel.Result.
        pendingResult?.error("VPN_PERMISSION_CANCELLED", "Superseded by a new prepare request", null)
        pendingResult = result
        startActivityForResult(intent, VPN_PERMISSION_REQUEST)
    }

    private fun startVpn(
        config: String,
        engine: String,
        killSwitch: Boolean,
        ipv6Block: Boolean,
        doh: Boolean,
        result: MethodChannel.Result
    ) {
        val receiver = createServiceResultReceiver(result, "start")
        val intent = Intent(this, KryvnoxVpnService::class.java).apply {
            action = KryvnoxVpnService.ACTION_START
            putExtra(KryvnoxVpnService.EXTRA_CONFIG, config)
            putExtra(KryvnoxVpnService.EXTRA_ENGINE, engine)
            putExtra(KryvnoxVpnService.EXTRA_KILL_SWITCH, killSwitch)
            putExtra(KryvnoxVpnService.EXTRA_IPV6_BLOCK, ipv6Block)
            putExtra(KryvnoxVpnService.EXTRA_DOH, doh)
            putExtra(KryvnoxVpnService.EXTRA_RESULT_RECEIVER, receiver)
            KryvnoxVpnService.attachCallerToken(this)
        }
        try {
            if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O) {
                startForegroundService(intent)
            } else {
                startService(intent)
            }
        } catch (error: Exception) {
            receiver.send(
                KryvnoxVpnService.RESULT_ERROR,
                Bundle().apply { putString("error", error.message) }
            )
        }
    }

    private fun stopVpn(result: MethodChannel.Result) {
        val receiver = createServiceResultReceiver(result, "stop")
        val intent = Intent(this, KryvnoxVpnService::class.java).apply {
            action = KryvnoxVpnService.ACTION_STOP
            putExtra(KryvnoxVpnService.EXTRA_RESULT_RECEIVER, receiver)
            KryvnoxVpnService.attachCallerToken(this)
        }
        try {
            startService(intent)
        } catch (error: Exception) {
            receiver.send(
                KryvnoxVpnService.RESULT_ERROR,
                Bundle().apply { putString("error", error.message) }
            )
        }
    }

    private fun rotateGateway(config: String, result: MethodChannel.Result) {
        val receiver = createServiceResultReceiver(result, "rotate")
        val intent = Intent(this, KryvnoxVpnService::class.java).apply {
            action = KryvnoxVpnService.ACTION_ROTATE
            putExtra(KryvnoxVpnService.EXTRA_CONFIG, config)
            putExtra(KryvnoxVpnService.EXTRA_RESULT_RECEIVER, receiver)
            KryvnoxVpnService.attachCallerToken(this)
        }
        try {
            startService(intent)
        } catch (error: Exception) {
            receiver.send(
                KryvnoxVpnService.RESULT_ERROR,
                Bundle().apply { putString("error", error.message) }
            )
        }
    }

    private fun createServiceResultReceiver(
        result: MethodChannel.Result,
        operation: String
    ): ResultReceiver {
        val handler = Handler(Looper.getMainLooper())
        val completed = AtomicBoolean(false)
        val timeout = Runnable {
            if (completed.compareAndSet(false, true)) {
                result.error("VPN_SERVICE_TIMEOUT", "VPN $operation timed out", null)
            }
        }
        handler.postDelayed(timeout, 30_000L)
        return object : ResultReceiver(handler) {
            override fun onReceiveResult(resultCode: Int, resultData: Bundle?) {
                if (!completed.compareAndSet(false, true)) {
                    return
                }
                handler.removeCallbacks(timeout)
                val expectedCode = when (operation) {
                    "start", "rotate" -> KryvnoxVpnService.RESULT_STARTED
                    else -> KryvnoxVpnService.RESULT_STOPPED
                }
                if (resultCode == expectedCode) {
                    result.success(true)
                } else {
                    result.error(
                        "VPN_${operation.uppercase()}_FAILED",
                        resultData?.getString("error") ?: "VPN $operation failed",
                        null
                    )
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        // A shortcut tap while the app is already open arrives here.
        when (intent.action) {
            "dev.kryvnox.vpn.SHORTCUT_CONNECT" -> pendingShortcutAction = "connect"
            "dev.kryvnox.vpn.SHORTCUT_DISCONNECT" -> pendingShortcutAction = "disconnect"
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == VPN_PERMISSION_REQUEST) {
            val granted = resultCode == Activity.RESULT_OK
            pendingResult?.success(granted)
            pendingResult = null
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    private fun masterKeystoreKey(): javax.crypto.SecretKey {
        val alias = "kryvnox_master_keystore"
        val ks = java.security.KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        if (ks.containsAlias(alias)) {
            val existing = ks.getKey(alias, null)
            if (existing is javax.crypto.SecretKey) return existing
        }
        val spec = android.security.keystore.KeyGenParameterSpec.Builder(
            alias,
            android.security.keystore.KeyProperties.PURPOSE_ENCRYPT or
                android.security.keystore.KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(android.security.keystore.KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(android.security.keystore.KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setRandomizedEncryptionRequired(true)
            .build()
        val kg = javax.crypto.KeyGenerator.getInstance(
            android.security.keystore.KeyProperties.KEY_ALGORITHM_AES,
            "AndroidKeyStore",
        )
        kg.init(spec)
        return kg.generateKey()
            ?: (ks.getKey(alias, null) as? javax.crypto.SecretKey)
            ?: throw IllegalStateException("Android Keystore key unavailable")
    }

    private fun keystoreProtect(plainUtf8: String): String {
        val cipher = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(javax.crypto.Cipher.ENCRYPT_MODE, masterKeystoreKey())
        val iv = cipher.iv
        val ct = cipher.doFinal(plainUtf8.toByteArray(Charsets.UTF_8))
        val out = ByteArray(iv.size + ct.size)
        System.arraycopy(iv, 0, out, 0, iv.size)
        System.arraycopy(ct, 0, out, iv.size, ct.size)
        return android.util.Base64.encodeToString(out, android.util.Base64.NO_WRAP)
    }

    private fun keystoreUnprotect(wrappedB64: String): String {
        val blob = android.util.Base64.decode(wrappedB64, android.util.Base64.NO_WRAP)
        require(blob.size > 12 + 16) { "Invalid wrapped master key blob" }
        val iv = blob.copyOfRange(0, 12)
        val ct = blob.copyOfRange(12, blob.size)
        val cipher = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(
            javax.crypto.Cipher.DECRYPT_MODE,
            masterKeystoreKey(),
            javax.crypto.spec.GCMParameterSpec(128, iv),
        )
        return String(cipher.doFinal(ct), Charsets.UTF_8)
    }

    override fun onDestroy() {
        pendingResult?.error("ACTIVITY_DESTROYED", "Activity destroyed before VPN permission completed", null)
        pendingResult = null
        super.onDestroy()
    }
}
