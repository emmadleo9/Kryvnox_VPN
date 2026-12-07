package dev.kryvnox.vpn

import android.util.Log
import android.net.VpnService
import io.nekohasekai.libbox.CommandServer
import io.nekohasekai.libbox.CommandServerHandler
import io.nekohasekai.libbox.Libbox
import io.nekohasekai.libbox.OverrideOptions
import io.nekohasekai.libbox.SetupOptions
import io.nekohasekai.libbox.SystemProxyStatus
import java.security.SecureRandom

class LibboxRuntime(private val service: VpnService) {
    private var commandServer: CommandServer? = null
    private var setupDone = false

    companion object {
        /**
         * Random secret presented to the libbox command server. An empty
         * secret would let any local process connect to the control port;
         * a random per-runtime value ensures only this process (which
         * generated it) can authenticate.
         */
        private fun generateSecret(): String {
            val bytes = ByteArray(32)
            SecureRandom().nextBytes(bytes)
            return bytes.joinToString("") { "%02x".format(it) }
        }
    }

    @Synchronized
    fun start(config: String) {
        if (commandServer != null) {
            throw IllegalStateException("sing-box is already running")
        }

        if (!setupDone) {
            val files = service.filesDir
            val setup = SetupOptions().apply {
                setBasePath(files.absolutePath)
                setWorkingPath(files.absolutePath)
                setTempPath(service.cacheDir.absolutePath)
                setFixAndroidStack(true)
                setCommandServerListenPort(0)
                setCommandServerSecret(generateSecret())
                setLogMaxLines(300)
                setDebug(false)
                setCrashReportSource("kryvnox")
                setAppVersion("1.0.1")
                setAppMarketingVersion("1.0.1")
                setOomKillerEnabled(false)
                setOomKillerDisabled(false)
                setOomMemoryLimit(0)
                setPowerReportEnabled(false)
                setPlatformMetadata("{}")
            }
            Libbox.setup(setup)
            setupDone = true
        }

        val handler = object : CommandServerHandler {
            override fun serviceStop() {
                service.stopSelf()
            }

            override fun serviceReload() {
                throw UnsupportedOperationException("Reload must be requested by Kryvnox")
            }

            override fun getSystemProxyStatus() = SystemProxyStatus().apply {
                setAvailable(false)
                setEnabled(false)
            }

            override fun setSystemProxyEnabled(enabled: Boolean) {
                if (enabled) {
                    throw UnsupportedOperationException(
                        "Android system proxy mode is not supported",
                    )
                }
            }

            override fun triggerNativeCrash() {
                throw UnsupportedOperationException("Native crash testing is disabled")
            }

            override fun writeDebugMessage(message: String) {
                Log.d("KryvnoxLibbox", message)
            }

            override fun connectSSHAgent(): Int {
                throw UnsupportedOperationException("SSH agent is not available on Android")
            }
        }
        val server = CommandServer(handler, LibboxAndroidPlatform(service))
        try {
            server.start()
            server.startOrReloadService(config, OverrideOptions())
            commandServer = server
        } catch (error: Exception) {
            server.close()
            throw error
        }
    }

    @Synchronized
    fun reload(config: String) {
        val server = commandServer
            ?: throw IllegalStateException("sing-box is not running")
        server.startOrReloadService(config, OverrideOptions())
    }

    @Synchronized
    fun stop() {
        val server = commandServer ?: return
        commandServer = null
        try {
            server.closeService()
        } finally {
            server.close()
        }
    }

    @Synchronized
    fun isRunning() = commandServer != null
}
