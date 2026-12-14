package dev.kryvnox.vpn

import android.net.ConnectivityManager
import android.net.IpPrefix
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.VpnService
import android.os.Build
import io.nekohasekai.libbox.BridgeOptions
import io.nekohasekai.libbox.BridgeSession
import io.nekohasekai.libbox.ConnectionOwner
import io.nekohasekai.libbox.InterfaceUpdateListener
import io.nekohasekai.libbox.LocalDNSTransport
import io.nekohasekai.libbox.NeighborUpdateListener
import io.nekohasekai.libbox.NetworkInterface
import io.nekohasekai.libbox.NetworkInterfaceIterator
import io.nekohasekai.libbox.Notification
import io.nekohasekai.libbox.PlatformInterface
import io.nekohasekai.libbox.PlatformUser
import io.nekohasekai.libbox.RoutePrefix
import io.nekohasekai.libbox.RoutePrefixIterator
import io.nekohasekai.libbox.ShellSession
import io.nekohasekai.libbox.StringIterator
import io.nekohasekai.libbox.TunOptions
import io.nekohasekai.libbox.WIFIState
import java.net.InetAddress
import java.net.InetSocketAddress
import java.util.concurrent.ConcurrentHashMap

internal class LibboxAndroidPlatform(
    private val vpnService: VpnService,
) : PlatformInterface {
    private val connectivity =
        vpnService.getSystemService(ConnectivityManager::class.java)
    private val networkCallbacks =
        ConcurrentHashMap<InterfaceUpdateListener, ConnectivityManager.NetworkCallback>()

    override fun usePlatformAutoDetectInterfaceControl() = true

    override fun autoDetectInterfaceControl(fd: Int) {
        if (!vpnService.protect(fd)) {
            throw IllegalStateException("Android could not protect an engine socket")
        }
    }

    override fun openTun(options: TunOptions): Int {
        val builder = vpnService.Builder()
            .setSession("Kryvnox VPN")
            .setMtu(options.getMTU().takeIf { it > 0 } ?: 1280)

        addAddresses(builder, options.getInet4Address())
        addAddresses(builder, options.getInet6Address())
        addRoutes(builder, options.getInet4RouteAddress())
        addRoutes(builder, options.getInet6RouteAddress())
        addRoutes(builder, options.getInet4RouteRange())
        addRoutes(builder, options.getInet6RouteRange())
        addExcludedRoutes(builder, options.getInet4RouteExcludeAddress())
        addExcludedRoutes(builder, options.getInet6RouteExcludeAddress())

        val dns = options.getDNSServerAddress()
        var dnsServers = 0
        while (dns.hasNext()) {
            builder.addDnsServer(dns.next())
            dnsServers++
        }
        if (dnsServers == 0) {
            // No DNS server advertised by libbox: Android apps would fall
            // back to the pre-tunnel system resolver. Point them at
            // 1.1.1.1 instead — sing-box hijacks port-53 traffic entering
            // the TUN and answers it from its own DoH DNS section.
            builder.addDnsServer("1.1.1.1")
        }

        val descriptor = builder.establish()
            ?: throw IllegalStateException("Android did not create the VPN interface")
        return descriptor.detachFd()
    }

    override fun findConnectionOwner(
        ipProtocol: Int,
        sourceAddress: String,
        sourcePort: Int,
        destinationAddress: String,
        destinationPort: Int,
    ): ConnectionOwner {
        // sing-box >= 1.12 dereferences the returned owner without a nil
        // check, so this must never return null (it previously crashed the
        // whole process with a Go panic on the first TUN packet).
        val owner = ConnectionOwner()
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val uid = connectivity.getConnectionOwnerUid(
                    ipProtocol,
                    InetSocketAddress(InetAddress.getByName(sourceAddress), sourcePort),
                    InetSocketAddress(
                        InetAddress.getByName(destinationAddress),
                        destinationPort,
                    ),
                )
                owner.userId = uid
                val packages = vpnService.packageManager.getPackagesForUid(uid)
                owner.setAndroidPackageNames(
                    stringIterator(packages?.toList() ?: emptyList())
                )
            } else {
                owner.userId = -1
            }
        } catch (_: Exception) {
            owner.userId = -1
        }
        return owner
    }

    override fun startDefaultInterfaceMonitor(listener: InterfaceUpdateListener) {
        if (networkCallbacks.containsKey(listener)) return
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) = publishNetwork(listener, network)
            override fun onCapabilitiesChanged(
                network: Network,
                capabilities: NetworkCapabilities,
            ) = publishNetwork(listener, network, capabilities)

            override fun onLost(network: Network) {
                val lostCaps = connectivity.getNetworkCapabilities(network)
                if (lostCaps?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true) {
                    return
                }
                val lostName = connectivity.getLinkProperties(network)?.interfaceName.orEmpty()
                if (lostName.startsWith("tun")) return
                listener.updateDefaultInterface("", -1, false, false)
                listener.updateNetworkPath("disconnected")
            }
        }
        val previous = networkCallbacks.putIfAbsent(listener, callback)
        if (previous == null) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                connectivity.registerDefaultNetworkCallback(callback)
            } else {
                connectivity.registerNetworkCallback(
                    NetworkRequest.Builder().build(),
                    callback,
                )
            }
        }
        publishUnderlyingDefault(listener)
    }

    override fun closeDefaultInterfaceMonitor(listener: InterfaceUpdateListener) {
        networkCallbacks.remove(listener)?.let(connectivity::unregisterNetworkCallback)
    }

    override fun getInterfaces(): NetworkInterfaceIterator {
        val entries = mutableListOf<NetworkInterface>()
        val linkPropsByName = mutableMapOf<String, android.net.LinkProperties>()
        val meteredByName = mutableMapOf<String, Boolean>()
        val typeByName = mutableMapOf<String, Int>()
        try {
            for (network in connectivity.allNetworks) {
                val lp = connectivity.getLinkProperties(network) ?: continue
                val caps = connectivity.getNetworkCapabilities(network)
                val name = lp.interfaceName ?: continue
                linkPropsByName[name] = lp
                meteredByName[name] = caps?.hasCapability(
                    NetworkCapabilities.NET_CAPABILITY_NOT_METERED,
                ) == false
                typeByName[name] = when {
                    caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true -> 0
                    caps?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true -> 1
                    caps?.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) == true -> 2
                    else -> 3
                }
            }
        } catch (_: Exception) {
        }
        val interfaces = java.net.NetworkInterface.getNetworkInterfaces()
        while (interfaces.hasMoreElements()) {
            val networkInterface = interfaces.nextElement()
            if (!networkInterface.isUp) continue
            // sing-box >= 1.12 parses these with netip.MustParsePrefix, so
            // each entry must be a CIDR prefix ("10.0.0.2/24"), not a bare
            // IP — a bare IPv6 link-local address panics the Go runtime.
            val addressList = networkInterface.interfaceAddresses.map { ia ->
                val host = ia.address.hostAddress.substringBefore('%')
                "$host/${ia.networkPrefixLength}"
            }
            val linkProps = linkPropsByName[networkInterface.name]
            val dnsServers = linkProps?.dnsServers?.mapNotNull { it.hostAddress }
                ?: emptyList()
            val gateways = linkProps?.routes?.mapNotNull { route ->
                route.gateway?.hostAddress?.takeIf { it != "0.0.0.0" && it != "::" }
            } ?: emptyList()
            var flags = 1
            if (networkInterface.isLoopback) {
                flags = flags or 4
            } else if (networkInterface.isPointToPoint) {
                flags = flags or 8
            } else {
                flags = flags or 2
            }
            if (networkInterface.supportsMulticast()) {
                flags = flags or 16
            }
            val item = NetworkInterface().apply {
                setName(networkInterface.name)
                setIndex(networkInterface.index)
                setMTU(networkInterface.mtu)
                setFlags(flags)
                setType(typeByName[networkInterface.name] ?: 3)
                setMetered(meteredByName[networkInterface.name] ?: false)
                setAddresses(stringIterator(addressList))
                setDNSServer(stringIterator(dnsServers))
                setGateway(stringIterator(gateways))
            }
            entries.add(item)
        }
        return object : NetworkInterfaceIterator {
            private var index = 0
            override fun hasNext() = index < entries.size
            override fun next() = entries[index++]
        }
    }

    override fun underNetworkExtension() = false
    override fun includeAllNetworks() = false
    override fun readWIFIState() = WIFIState("", "")
    override fun clearDNSCache() = Unit
    override fun sendNotification(notification: Notification) = Unit
    override fun cancelNotification(identifier: String, typeID: Int) = Unit
    override fun startNeighborMonitor(listener: NeighborUpdateListener) = Unit
    override fun closeNeighborMonitor(listener: NeighborUpdateListener) = Unit
    override fun registerMyInterface(name: String) = Unit
    override fun usePlatformShell() = false
    override fun checkPlatformShell() {
        throw UnsupportedOperationException("Platform shell is not available on Android")
    }

    override fun openShellSession(
        user: PlatformUser,
        command: String,
        environ: StringIterator,
        term: String,
        rows: Int,
        cols: Int,
    ): ShellSession? {
        throw UnsupportedOperationException("Platform shell is not available on Android")
    }

    override fun lookupUser(username: String): PlatformUser? = null
    override fun lookupSFTPServer(): String = ""
    override fun readSystemSSHHostKey(): String = ""
    override fun tailscaleHostname(): String = ""
    override fun usePlatformBridge() = false
    override fun createBridge(options: BridgeOptions): BridgeSession? = null
    override fun localDNSTransport(): LocalDNSTransport? = null

    private fun publishUnderlyingDefault(listener: InterfaceUpdateListener) {
        try {
            for (network in connectivity.allNetworks) {
                val caps = connectivity.getNetworkCapabilities(network) ?: continue
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) continue
                if (!caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) continue
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) ||
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
                ) {
                    publishNetwork(listener, network, caps)
                    return
                }
            }
        } catch (_: Exception) {
        }
    }

    private fun publishNetwork(
        listener: InterfaceUpdateListener,
        network: Network,
        knownCapabilities: NetworkCapabilities? = null,
    ) {
        val linkProperties = connectivity.getLinkProperties(network)
        val interfaceName = linkProperties?.interfaceName.orEmpty()
        val interfaceIndex = try {
            java.net.NetworkInterface.getByName(interfaceName)?.index ?: -1
        } catch (_: Exception) {
            -1
        }
        val capabilities = knownCapabilities ?: connectivity.getNetworkCapabilities(network)
        if (capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true) {
            publishUnderlyingDefault(listener)
            return
        }
        val metered = capabilities?.hasCapability(
            NetworkCapabilities.NET_CAPABILITY_NOT_METERED,
        ) == false
        listener.updateDefaultInterface(interfaceName, interfaceIndex, metered, false)
        listener.updateNetworkPath(
            when {
                capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true -> "wifi"
                capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true ->
                    "cellular"
                capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) == true ->
                    "ethernet"
                else -> "other"
            },
        )
    }

    private fun addAddresses(
        builder: VpnService.Builder,
        prefixes: RoutePrefixIterator,
    ) {
        while (prefixes.hasNext()) {
            val prefix = prefixes.next()
            builder.addAddress(
                java.net.InetAddress.getByName(prefix.address()),
                prefix.prefix(),
            )
        }
    }

    private fun addRoutes(
        builder: VpnService.Builder,
        prefixes: RoutePrefixIterator,
    ) {
        while (prefixes.hasNext()) {
            val prefix = prefixes.next()
            builder.addRoute(
                java.net.InetAddress.getByName(prefix.address()),
                prefix.prefix(),
            )
        }
    }

    private fun addExcludedRoutes(
        builder: VpnService.Builder,
        prefixes: RoutePrefixIterator,
    ) {
        while (prefixes.hasNext()) {
            val prefix = prefixes.next()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val addr = java.net.InetAddress.getByName(prefix.address())
                builder.excludeRoute(IpPrefix(addr, prefix.prefix()))
            } else {
                throw UnsupportedOperationException(
                    "This Android version cannot safely apply sing-box excluded routes",
                )
            }
        }
    }

    private fun stringIterator(values: List<String>) = object : StringIterator {
        private var index = 0
        override fun hasNext() = index < values.size
        override fun len() = values.size
        override fun next() = values[index++]
    }
}
