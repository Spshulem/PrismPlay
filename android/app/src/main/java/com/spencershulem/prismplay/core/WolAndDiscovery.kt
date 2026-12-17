package com.spencershulem.prismplay.core

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket

data class DiscoveredPlayStationConsole(
    val hostId: String,
    val name: String,
    val model: String,
    val address: String,
    val port: Int,
    val systemVersion: String? = null,
    val isStandby: Boolean = false
)

data class MoonlightServerInfo(
    val hostname: String,
    val uniqueId: String,
    val macAddress: String? = null,
    val httpsPort: Int = 47984,
    val externalPort: Int = 47989,
    val isPaired: Boolean = false,
    val currentGame: Int = 0,
    val supportsHevc: Boolean = true
)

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

    fun buildPsDiscoveryProbe(isPs5: Boolean = true): ByteArray {
        val ddp = if (isPs5) "00030010" else "00020020"
        return "SRCH * HTTP/1.1\r\ndevice-discovery-protocol-version:$ddp\r\n\r\n".toByteArray()
    }

    fun buildPsWakeupPacket(credentialId: String, isPs5: Boolean = true): ByteArray {
        val ddp = if (isPs5) "00030010" else "00020020"
        return (
            "WAKEUP * HTTP/1.1\r\nclient-type:vr\r\nauth-type:R\r\n" +
                "user-credential:$credentialId\r\ndevice-discovery-protocol-version:$ddp\r\n\r\n"
            ).toByteArray()
    }

    fun parsePsDiscoveryResponse(data: ByteArray, sourceAddress: String): DiscoveredPlayStationConsole? {
        val text = data.toString(Charsets.UTF_8)
        val lines = text.split("\r\n")
        val first = lines.firstOrNull() ?: return null
        if (!first.contains("HTTP/1.1")) return null
        val isStandby = first.contains("620")
        val headers = HashMap<String, String>()
        for (line in lines.drop(1)) {
            val colon = line.indexOf(':')
            if (colon > 0) {
                val key = line.substring(0, colon).trim().lowercase()
                val value = line.substring(colon + 1).trim()
                headers[key] = value
            }
        }
        return DiscoveredPlayStationConsole(
            hostId = headers["host-id"]?.takeIf { it.isNotBlank() } ?: sourceAddress,
            name = headers["host-name"]?.takeIf { it.isNotBlank() } ?: "PlayStation ($sourceAddress)",
            model = headers["host-type"]?.takeIf { it.isNotBlank() } ?: "PS5",
            address = sourceAddress,
            port = headers["host-request-port"]?.toIntOrNull() ?: 9295,
            systemVersion = headers["system-version"],
            isStandby = isStandby
        )
    }

    suspend fun discoverPsConsoles(timeoutMs: Int = 1400): List<DiscoveredPlayStationConsole> =
        withContext(Dispatchers.IO) {
            val found = mutableListOf<DiscoveredPlayStationConsole>()
            val seen = HashSet<String>()
            runCatching {
                DatagramSocket().use { sock ->
                    sock.broadcast = true
                    sock.soTimeout = timeoutMs.coerceAtLeast(300)
                    val bcast = InetAddress.getByName("255.255.255.255")
                    val p5 = buildPsDiscoveryProbe(true)
                    val p4 = buildPsDiscoveryProbe(false)
                    sock.send(DatagramPacket(p5, p5.size, bcast, 9302))
                    sock.send(DatagramPacket(p4, p4.size, bcast, 987))

                    val deadline = System.currentTimeMillis() + timeoutMs
                    val buf = ByteArray(2048)
                    while (System.currentTimeMillis() < deadline) {
                        val pkt = DatagramPacket(buf, buf.size)
                        val ok = runCatching { sock.receive(pkt) }.isSuccess
                        if (!ok) break
                        val console = parsePsDiscoveryResponse(
                            pkt.data.copyOf(pkt.length),
                            pkt.address.hostAddress.orEmpty()
                        )
                        if (console != null && seen.add(console.hostId)) {
                            found.add(console)
                        }
                    }
                }
            }
            found
        }

    suspend fun sendPsWakeup(address: String, credentialId: String, isPs5: Boolean = true): Result<Unit> =
        withContext(Dispatchers.IO) {
            runCatching {
                val port = if (isPs5) 9302 else 987
                val bytes = buildPsWakeupPacket(credentialId, isPs5)
                DatagramSocket().use { sock ->
                    val addr = InetAddress.getByName(address)
                    sock.send(DatagramPacket(bytes, bytes.size, addr, port))
                }
            }
        }

    private fun extractXmlTag(xml: String, tag: String): String? {
        val open = "<$tag>"
        val close = "</$tag>"
        val s = xml.indexOf(open)
        if (s < 0) return null
        val start = s + open.length
        val end = xml.indexOf(close, start)
        if (end < 0) return null
        return xml.substring(start, end).trim()
    }

    fun parseMoonlightServerInfo(xml: String): MoonlightServerInfo? {
        val hostname = extractXmlTag(xml, "hostname")?.takeIf { it.isNotBlank() } ?: return null
        val uniqueId = extractXmlTag(xml, "uniqueid") ?: hostname
        val mac = extractXmlTag(xml, "mac")?.takeIf { it.isNotBlank() }
        val httpsPort = extractXmlTag(xml, "HttpsPort")?.toIntOrNull() ?: 47984
        val externalPort = extractXmlTag(xml, "ExternalPort")?.toIntOrNull() ?: 47989
        val isPaired = extractXmlTag(xml, "PairStatus") == "1"
        val currentGame = extractXmlTag(xml, "currentgame")?.toIntOrNull() ?: 0
        val codecMode = extractXmlTag(xml, "ServerCodecModeSupport")?.toIntOrNull() ?: 256
        return MoonlightServerInfo(
            hostname = hostname,
            uniqueId = uniqueId,
            macAddress = mac,
            httpsPort = httpsPort,
            externalPort = externalPort,
            isPaired = isPaired,
            currentGame = currentGame,
            supportsHevc = (codecMode and 0x100) != 0 || codecMode >= 256
        )
    }

    fun parseMoonlightAppList(xml: String, hostId: String, hostName: String): List<CatalogItem> {
        val apps = mutableListOf<CatalogItem>()
        var cursor = 0
        while (true) {
            val s = xml.indexOf("<App>", cursor)
            if (s < 0) break
            val e = xml.indexOf("</App>", s + 5)
            if (e < 0) break
            val block = xml.substring(s + 5, e)
            val appId = extractXmlTag(block, "ID")
            val title = extractXmlTag(block, "AppTitle")
            if (!appId.isNullOrBlank() && !title.isNullOrBlank()) {
                val hdr = extractXmlTag(block, "IsHdrSupported") != "0"
                apps.add(
                    CatalogItem(
                        id = "moonlight:$hostId:$appId",
                        providerId = ProviderId.MOONLIGHT,
                        title = title,
                        subtitle = "Host: $hostName",
                        storefront = "Sunshine / Apollo",
                        isConsoleTarget = false,
                        supportsHdr = hdr,
                        supports120Hz = true,
                        metadata = mapOf("hostId" to hostId, "appId" to appId)
                    )
                )
            }
            cursor = e + 6
        }
        return apps
    }

    suspend fun queryMoonlightHost(
        client: OkHttpClient,
        address: String,
        port: Int
    ): Pair<MoonlightServerInfo, List<CatalogItem>> = withContext(Dispatchers.IO) {
        val infoReq = Request.Builder().url("http://$address:$port/serverinfo").build()
        val infoXml = client.newCall(infoReq).execute().use { resp ->
            resp.body?.string().orEmpty()
        }
        val info = parseMoonlightServerInfo(infoXml) ?: error("Invalid /serverinfo XML from $address:$port")
        val apps = if (info.isPaired) {
            runCatching {
                val appReq = Request.Builder().url("http://$address:$port/applist").build()
                client.newCall(appReq).execute().use { resp ->
                    parseMoonlightAppList(resp.body?.string().orEmpty(), info.uniqueId, info.hostname)
                }
            }.getOrDefault(emptyList())
        } else {
            emptyList()
        }
        info to apps
    }
}
