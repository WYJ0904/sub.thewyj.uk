package com.follow.clash.core

import android.net.InetAddresses
import android.os.Build
import com.follow.clash.core.mobile.Mobile
import com.follow.clash.core.mobile.ResultHandler
import com.follow.clash.core.mobile.TunHandler
import java.net.InetAddress
import java.net.InetSocketAddress

/**
 * Thin Kotlin wrapper over the locked FlClash v0.9.5 / Mihomo v1.19.34
 * gomobile library (`libclash.so`, compiled from `C:\dev\FlClash\core`).
 */
object Core {
    fun load() = Mobile.touch()

    fun forceGC() = Mobile.forceGC()

    fun updateDNS(dns: String) = Mobile.updateDns(dns)

    fun resetNetwork() = Mobile.resetNetwork()

    private fun parseInetSocketAddress(address: String): InetSocketAddress {
        val trimmed = address.trim()
        val host: String
        val portStr: String
        if (trimmed.startsWith("[")) {
            val closeIdx = trimmed.indexOf(']')
            require(closeIdx > 1 && closeIdx + 2 <= trimmed.length && trimmed[closeIdx + 1] == ':') {
                "Invalid IPv6 address: $address"
            }
            host = trimmed.substring(1, closeIdx)
            portStr = trimmed.substring(closeIdx + 2)
        } else {
            val colonIdx = trimmed.lastIndexOf(':')
            require(colonIdx > 0 && colonIdx + 1 < trimmed.length) {
                "Invalid address: $address"
            }
            host = trimmed.substring(0, colonIdx)
            portStr = trimmed.substring(colonIdx + 1)
        }
        val port = portStr.toIntOrNull()
            ?: throw IllegalArgumentException("Invalid port in address: $address")
        require(port in 0..65535) { "Port out of range in address: $address" }
        val zoneIdx = host.indexOf('%')
        val cleanHost = if (zoneIdx >= 0) host.substring(0, zoneIdx) else host
        val addr = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            InetAddresses.parseNumericAddress(cleanHost)
        } else {
            InetAddress.getByName(cleanHost)
        }
        return InetSocketAddress(addr, port)
    }

    fun startTun(
        fd: Int,
        protect: (Int) -> Boolean,
        resolveUid: (protocol: Int, source: InetSocketAddress, target: InetSocketAddress) -> Int,
        resolvePackage: (uid: Int) -> String,
        stack: String,
        address: String,
        dns: String,
        options: String,
    ): Boolean {
        return Mobile.startTun(
            fd,
            object : TunHandler {
                override fun protect(fd: Int): Boolean = protect(fd)

                override fun resolveUid(
                    protocol: Int,
                    source: String,
                    target: String,
                ): Int {
                    return try {
                        resolveUid(
                            protocol,
                            parseInetSocketAddress(source),
                            parseInetSocketAddress(target),
                        )
                    } catch (_: Throwable) {
                        -1
                    }
                }

                override fun resolvePackage(uid: Int): String = resolvePackage(uid)
            },
            stack,
            address,
            dns,
            options,
        )
    }

    fun invokeMethod(
        data: String,
        cb: (result: ByteArray?) -> Unit,
    ) {
        Mobile.invokeMethod(data, ResultHandler { result -> cb(result) })
    }

    fun updateEventListener(
        callback: ((result: ByteArray) -> Unit)?,
    ) {
        Mobile.setEventListener(
            callback?.let { ResultHandler { result -> it(result ?: ByteArray(0)) } },
        )
    }

    fun quickSetup(
        initParamsString: String,
        setupParamsString: String,
        callback: (result: String?) -> Unit,
    ) {
        Mobile.quickSetup(
            initParamsString,
            setupParamsString,
            ResultHandler { result -> callback(result?.decodeToString()) },
        )
    }

    fun stopTun() = Mobile.stopTun()

    fun startListener() = Mobile.startListener()

    fun stopListener() = Mobile.stopListener()

    fun getTraffic(onlyStatisticsProxy: Boolean): String =
        Mobile.getTraffic(onlyStatisticsProxy)

    fun getTotalTraffic(onlyStatisticsProxy: Boolean): String =
        Mobile.getTotalTraffic(onlyStatisticsProxy)
}
