package dev.kryvnox.vpn

import android.app.Activity
import android.content.Intent
import android.net.VpnService
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "dev.kryvnox.vpn/vpn"
        private const val VPN_PERMISSION_REQUEST = 41021
        private val statsExecutor = Executors.newSingleThreadExecutor()
    }

    private var pendingResult: MethodChannel.Result? = null
    private var pendingConfig: String? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "prepare" -> prepareVpn(result)
                    "start" -> {
                        val config = call.argument<String>("config")
                        val killSwitch = call.argument<Boolean>("killSwitch") ?: true
                        val ipv6Block = call.argument<Boolean>("ipv6Block") ?: true
                        val doh = call.argument<Boolean>("doh") ?: true
                        if (config.isNullOrBlank()) {
                            result.error("INVALID_CONFIG", "WireGuard config is required", null)
                        } else {
                            startVpn(config, killSwitch, ipv6Block, doh, result)
                        }
                    }
                    "stop" -> stopVpn(result)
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
                    "isPrepared" -> result.success(VpnService.prepare(this) == null)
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
        pendingResult = result
        startActivityForResult(intent, VPN_PERMISSION_REQUEST)
    }

    private fun startVpn(
        config: String,
        killSwitch: Boolean,
        ipv6Block: Boolean,
        doh: Boolean,
        result: MethodChannel.Result
    ) {
        val intent = Intent(this, KryvnoxVpnService::class.java).apply {
            action = KryvnoxVpnService.ACTION_START
            putExtra(KryvnoxVpnService.EXTRA_CONFIG, config)
            putExtra(KryvnoxVpnService.EXTRA_KILL_SWITCH, killSwitch)
            putExtra(KryvnoxVpnService.EXTRA_IPV6_BLOCK, ipv6Block)
            putExtra(KryvnoxVpnService.EXTRA_DOH, doh)
        }
        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O) {
            startForegroundService(intent)
        } else {
            startService(intent)
        }
        result.success(true)
    }

    private fun stopVpn(result: MethodChannel.Result) {
        val intent = Intent(this, KryvnoxVpnService::class.java).apply {
            action = KryvnoxVpnService.ACTION_STOP
        }
        startService(intent)
        result.success(true)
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
}
