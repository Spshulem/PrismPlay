package com.spencershulem.prismplay.core

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket

object WolAndDiscovery {
    fun parseMacBytes(mac: String): ByteArray {
        val hexOnly = mac.filter { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }
        require(hexOnly.length == 12) { "Invalid MAC address: $mac" }
        return ByteArray(6) { idx ->
            hexOnly.substring(idx * 2, idx * 2 + 2).toInt(16).toByte()
        }
    }

    fun buildMagicPacket(mac: String): ByteArray {
        val macBytes = parseMacBytes(mac)
        val packet = ByteArray(102)
        for (i in 0 until 6) {
            packet[i] = 0xFF.toByte()
        }
        for (rep in 0 until 16) {
            System.arraycopy(macBytes, 0, packet, 6 + rep * 6, 6)
        }
        return packet
    }

    suspend fun sendWakeOnLan(
        mac: String,
        broadcastAddress: String = "255.255.255.255",
        port: Int = 9
    ): Result<Unit> = withContext(Dispatchers.IO) {
        runCatching {
            val bytes = buildMagicPacket(mac)
            DatagramSocket().use { sock ->
                sock.broadcast = true
                val addr = InetAddress.getByName(broadcastAddress)
                sock.send(DatagramPacket(bytes, bytes.size, addr, port))
            }
        }
    }

    suspend fun probeTcpHost(host: String, port: Int, timeoutMs: Int = 1200): Boolean =
        withContext(Dispatchers.IO) {
            runCatching {
                Socket().use { sock ->
                    sock.connect(InetSocketAddress(host, port), timeoutMs)
                    true
                }
            }.getOrDefault(false)
        }
}
