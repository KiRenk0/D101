package com.aicoc.core.net

import com.aicoc.core.RuleSystem
import com.aicoc.core.json
import com.aicoc.core.newId
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import java.io.Closeable
import java.io.IOException
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.SocketException
import java.net.SocketTimeoutException

data class DiscoveredRoom(
    val host: String,
    val port: Int,
    val title: String,
    val system: RuleSystem,
    val seated: Int,
    val open: Int,
    val seenAt: Long,
) {
    val key: String get() = "$host:$port"
}

data class BeaconInfo(
    val title: String,
    val system: RuleSystem,
    val port: Int,
    val seated: Int,
    val open: Int,
)

@Serializable
private data class BeaconPacket(
    val app: String,
    val v: Int,
    val id: String = "",
    val title: String,
    val system: String = "coc7",
    val port: Int,
    val seated: Int = 0,
    val open: Int = 0,
)

object Discovery {
    const val DEFAULT_PORT = 38918
    internal const val APP_TAG = "d101"

    internal fun systemTag(s: RuleSystem): String = when (s) {
        RuleSystem.Dnd5e -> "dnd5e"
        RuleSystem.Cpred -> "cpred"
        RuleSystem.Custom -> "custom"
        RuleSystem.Coc7 -> "coc7"
    }

    internal fun parseSystem(s: String?): RuleSystem = when (s) {
        "dnd5e" -> RuleSystem.Dnd5e
        "cpred" -> RuleSystem.Cpred
        "custom" -> RuleSystem.Custom
        else -> RuleSystem.Coc7
    }
}

/** 局域网房间广播信标。只发送标题、规则、端口和人数，绝不包含房间码。 */
class RoomBeacon(
    private val info: () -> BeaconInfo?,
    scope: CoroutineScope,
    private val discoveryPort: Int = Discovery.DEFAULT_PORT,
    private val intervalMs: Long = 1500,
    private val extraTargets: List<String> = emptyList(),
) : Closeable {
    private val id = newId().replace("-", "")
    private val job: Job = scope.launch(Dispatchers.IO) { run() }

    private suspend fun run() {
        val socket = try {
            DatagramSocket().apply { broadcast = true }
        } catch (_: SocketException) {
            return
        }
        socket.use { udp ->
            while (coroutineContext().isActive) {
                try {
                    val cur = info()
                    if (cur != null && cur.port in 1..65535) {
                        val packet = BeaconPacket(
                            Discovery.APP_TAG,
                            PROTOCOL_VERSION,
                            id,
                            cur.title.take(60),
                            Discovery.systemTag(cur.system),
                            cur.port,
                            maxOf(0, cur.seated),
                            maxOf(0, cur.open),
                        )
                        val bytes = json.encodeToString(packet).toByteArray(Charsets.UTF_8)
                        for (addr in targets()) {
                            try {
                                udp.send(DatagramPacket(bytes, bytes.size, addr, discoveryPort))
                            } catch (_: IOException) {
                            }
                        }
                    }
                } catch (_: IOException) {
                } catch (_: RuntimeException) {
                }
                delay(intervalMs)
            }
        }
    }

    private suspend fun coroutineContext() = kotlin.coroutines.coroutineContext

    private fun targets(): List<InetAddress> {
        val out = linkedMapOf<String, InetAddress>()
        fun add(a: InetAddress) {
            a.hostAddress?.let { out.putIfAbsent(it, a) }
        }
        if (extraTargets.isEmpty()) {
            try {
                add(InetAddress.getByName("255.255.255.255"))
            } catch (_: IOException) {
            }
            try {
                val ifs = NetworkInterface.getNetworkInterfaces()
                while (ifs != null && ifs.hasMoreElements()) {
                    val ni = ifs.nextElement()
                    if (!ni.isUp || ni.isLoopback) continue
                    for (ia in ni.interfaceAddresses) {
                        val addr = ia.address
                        if (addr !is Inet4Address) continue
                        ia.broadcast?.let(::add)
                    }
                }
            } catch (_: SocketException) {
            }
        }
        for (raw in extraTargets) {
            try {
                add(InetAddress.getByName(raw))
            } catch (_: IOException) {
            }
        }
        return out.values.toList()
    }

    override fun close() {
        job.cancel()
    }
}

/** 局域网房间扫描器。以数据包源地址作为房主地址，过期自动移除。 */
class RoomScanner(
    private val scope: CoroutineScope,
    private val onChanged: (List<DiscoveredRoom>) -> Unit,
    private val discoveryPort: Int = Discovery.DEFAULT_PORT,
    private val timeoutMs: Long = 6000,
) : Closeable {
    private val rooms = linkedMapOf<String, DiscoveredRoom>()
    private var socket: DatagramSocket? = null
    private var listenJob: Job? = null
    private var sweepJob: Job? = null

    init {
        try {
            val udp = DatagramSocket(null)
            udp.reuseAddress = true
            udp.soTimeout = 500
            udp.bind(InetSocketAddress("0.0.0.0", discoveryPort))
            socket = udp
            listenJob = scope.launch(Dispatchers.IO) { listen(udp) }
            sweepJob = scope.launch(Dispatchers.IO) { sweep() }
        } catch (_: SocketException) {
            socket?.close()
            socket = null
        }
    }

    private fun snapshotLocked(): List<DiscoveredRoom> =
        rooms.values.sortedWith(compareBy({ it.title }, { it.host }))

    private fun listen(udp: DatagramSocket) {
        val buf = ByteArray(2048)
        while (!udp.isClosed) {
            val pkt = DatagramPacket(buf, buf.size)
            try {
                udp.receive(pkt)
            } catch (_: SocketTimeoutException) {
                continue
            } catch (_: IOException) {
                return
            }
            val text = try {
                String(pkt.data, pkt.offset, pkt.length, Charsets.UTF_8)
            } catch (_: Exception) {
                continue
            }
            val parsed = try {
                json.decodeFromString<BeaconPacket>(text)
            } catch (_: IllegalArgumentException) {
                continue
            }
            if (parsed.app != Discovery.APP_TAG || parsed.v != PROTOCOL_VERSION || parsed.port !in 1..65535 || parsed.title.isBlank()) continue
            val host = pkt.address?.hostAddress?.removePrefix("::ffff:") ?: continue
            val title = parsed.title.trim().take(60)
            val now = System.currentTimeMillis()
            val room = DiscoveredRoom(host, parsed.port, title, Discovery.parseSystem(parsed.system), maxOf(0, parsed.seated), maxOf(0, parsed.open), now)
            val key = if (parsed.id.isBlank()) room.key else "$host:${parsed.port}:${parsed.id}"
            val snap = synchronized(rooms) {
                val old = rooms[key]
                rooms[key] = room
                if (old == null || old.title != room.title || old.system != room.system || old.seated != room.seated || old.open != room.open) {
                    snapshotLocked()
                } else null
            }
            if (snap != null) scope.launch { onChanged(snap) }
        }
    }

    private suspend fun sweep() {
        while (socket?.isClosed == false) {
            delay(1000)
            val now = System.currentTimeMillis()
            val snap = synchronized(rooms) {
                val dead = rooms.entries.filter { now - it.value.seenAt > timeoutMs }.map { it.key }
                if (dead.isNotEmpty()) {
                    dead.forEach { rooms.remove(it) }
                    snapshotLocked()
                } else null
            }
            if (snap != null) scope.launch { onChanged(snap) }
        }
    }

    override fun close() {
        listenJob?.cancel()
        sweepJob?.cancel()
        socket?.close()
        socket = null
    }
}
