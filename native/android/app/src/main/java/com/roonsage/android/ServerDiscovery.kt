package com.roonsage.android

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo

/** Discovers `_roonsage._tcp.` servers on the local Wi-Fi network via Android NsdManager. */
class ServerDiscovery(context: Context) {
    data class FoundServer(val name: String, val url: String)

    private val nsd = context.getSystemService(Context.NSD_SERVICE) as NsdManager
    private val discovered = linkedMapOf<String, FoundServer>()
    private var listener: NsdManager.DiscoveryListener? = null
    private var onUpdate: (List<FoundServer>) -> Unit = {}

    // NsdManager resolves one service at a time; a second call while one runs fails.
    private val resolver = OneAtATime<NsdServiceInfo> { service -> resolve(service) }

    fun snapshot(): List<FoundServer> = synchronized(discovered) { discovered.values.toList() }

    fun start(update: (List<FoundServer>) -> Unit) {
        stop()
        onUpdate = update
        val discoveryListener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(regType: String) {}
            override fun onServiceFound(service: NsdServiceInfo) { resolver.submit(service) }
            override fun onServiceLost(service: NsdServiceInfo) {
                synchronized(discovered) { discovered.remove(service.serviceName) }
                onUpdate(snapshot())
            }
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) { stop() }
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) { stop() }
        }
        listener = discoveryListener
        runCatching { nsd.discoverServices("_roonsage._tcp.", NsdManager.PROTOCOL_DNS_SD, discoveryListener) }
    }

    private fun resolve(service: NsdServiceInfo) {
        try {
            @Suppress("DEPRECATION")
            nsd.resolveService(service, object : NsdManager.ResolveListener {
                override fun onResolveFailed(info: NsdServiceInfo, errorCode: Int) { resolver.finished() }
                override fun onServiceResolved(info: NsdServiceInfo) {
                    try {
                        val host = info.host?.hostAddress
                        val url = if (host == null) null else ServerUrlResolver.originFor(host, info.port)
                        if (url != null) {
                            val item = FoundServer(info.serviceName, url)
                            synchronized(discovered) { discovered[item.name] = item }
                            onUpdate(snapshot())
                        }
                    } finally {
                        resolver.finished()
                    }
                }
            })
        } catch (e: RuntimeException) {
            // For example "listener already in use": give the turn to the next service.
            resolver.finished()
        }
    }

    fun stop() {
        resolver.clear()
        listener?.let { runCatching { nsd.stopServiceDiscovery(it) } }
        listener = null
    }
}
