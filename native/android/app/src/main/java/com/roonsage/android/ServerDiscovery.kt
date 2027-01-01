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

    fun snapshot(): List<FoundServer> = synchronized(discovered) { discovered.values.toList() }

    fun start(onUpdate: (List<FoundServer>) -> Unit) {
        stop()
        val discoveryListener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(regType: String) {}
            override fun onServiceFound(service: NsdServiceInfo) {
                @Suppress("DEPRECATION")
                nsd.resolveService(service, object : NsdManager.ResolveListener {
                    override fun onResolveFailed(info: NsdServiceInfo, errorCode: Int) {}
                    override fun onServiceResolved(info: NsdServiceInfo) {
                        val host = info.host?.hostAddress ?: return
                        val port = if (info.port > 0) info.port else 5767
                        val item = FoundServer(info.serviceName, "http://$host:$port")
                        synchronized(discovered) { discovered[item.name] = item }
                        onUpdate(snapshot())
                    }
                })
            }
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

    fun stop() {
        listener?.let { runCatching { nsd.stopServiceDiscovery(it) } }
        listener = null
    }
}
