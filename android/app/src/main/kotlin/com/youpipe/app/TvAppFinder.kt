package com.youpipe.app

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Handler
import android.os.Looper
import android.util.Log
import java.net.Inet4Address

/**
 * Finds the YouPipe TV app on Android TVs: it announces itself on the Wi-Fi while it's on screen (PhoneLink.kt in
 * YouPipe-TV, docs/cast.md). Samsung TVs are asked directly instead (lib/player/tv_app.dart). Main thread only.
 */
class TvAppFinder(
    context: Context,
) {
    private val nsd = context.applicationContext.getSystemService(NsdManager::class.java)
    private val main = Handler(Looper.getMainLooper())

    /** Looks for [DURATION_MS] or until [wanted] is found, then answers with each app's `name`, `host` and `port`. */
    fun find(
        wanted: String?,
        onDone: (List<Map<String, Any>>) -> Unit,
    ) {
        val found = LinkedHashMap<String, Map<String, Any>>()
        // Older Android versions resolve one service at a time.
        val queue = ArrayDeque<NsdServiceInfo>()
        var resolving = false
        var done = false
        var finish = {}

        fun resolveNext() {
            if (resolving || done) return
            val next = queue.removeFirstOrNull() ?: return
            resolving = true
            @Suppress("DEPRECATION")
            nsd.resolveService(
                next,
                object : NsdManager.ResolveListener {
                    override fun onServiceResolved(info: NsdServiceInfo) {
                        val host =
                            (info.host as? Inet4Address)?.hostAddress
                                ?: info.attributes["ip"]?.toString(Charsets.UTF_8)?.takeIf { IPV4.matches(it) }
                        main.post {
                            if (host != null) {
                                found[host] = mapOf("name" to info.serviceName, "host" to host, "port" to info.port)
                            }
                            resolving = false
                            if (host != null && host == wanted) finish() else resolveNext()
                        }
                    }

                    override fun onResolveFailed(
                        info: NsdServiceInfo,
                        error: Int,
                    ) {
                        Log.w("YouPipe", "TV app ${info.serviceName}: resolving failed ($error)")
                        main.post {
                            resolving = false
                            resolveNext()
                        }
                    }
                },
            )
        }

        val listener =
            object : NsdManager.DiscoveryListener {
                override fun onServiceFound(info: NsdServiceInfo) {
                    main.post {
                        queue.add(info)
                        resolveNext()
                    }
                }

                override fun onStartDiscoveryFailed(
                    type: String,
                    error: Int,
                ) {
                    Log.w("YouPipe", "Looking for TV apps failed ($error)")
                }

                override fun onServiceLost(info: NsdServiceInfo) = Unit

                override fun onDiscoveryStarted(type: String) = Unit

                override fun onDiscoveryStopped(type: String) = Unit

                override fun onStopDiscoveryFailed(
                    type: String,
                    error: Int,
                ) = Unit
            }
        finish = {
            if (!done) {
                done = true
                runCatching { nsd.stopServiceDiscovery(listener) }
                onDone(found.values.toList())
            }
        }
        nsd.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, listener)
        main.postDelayed({ finish() }, DURATION_MS)
    }

    companion object {
        private const val SERVICE_TYPE = "_youpipe-tv._tcp"
        private const val DURATION_MS = 3000L
        private val IPV4 = Regex("""\d{1,3}(\.\d{1,3}){3}""")
    }
}
