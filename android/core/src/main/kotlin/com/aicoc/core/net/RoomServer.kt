package com.aicoc.core.net

import com.aicoc.core.CocException
import com.aicoc.core.newId
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch
import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.Inet4Address
import java.net.InetAddress
import java.net.NetworkInterface
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketException
import java.security.MessageDigest
import java.util.Base64
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * 纯 JDK 8 实现的局域网 RFC 6455 WebSocket 服务端，只负责收发，不理解游戏内容。
 * 回调统一派发到传入的 scope 上。
 */
class RoomServer(
    port: Int,
    private val scope: CoroutineScope,
    private val onConnect: (String, String) -> Unit,
    private val onMessage: (String, String) -> Unit,
    private val onDisconnect: (String) -> Unit,
) : Closeable {
    private sealed interface OutFrame {
        data class Text(val text: String) : OutFrame
        data class Pong(val data: ByteArray) : OutFrame
    }

    private class Client(val id: String, val socket: Socket) {
        val outbox = Channel<OutFrame>(Channel.UNLIMITED)
        val closed = AtomicBoolean(false)
    }

    private val server = try {
        ServerSocket(port)
    } catch (e: IOException) {
        throw CocException(if (e is java.net.BindException) "端口 $port 已被占用，请换一个" else "无法打开房间：${e.message}")
    }
    private val executor = Executors.newCachedThreadPool { r -> Thread(r, "d101-room-ws").apply { isDaemon = true } }
    private val clients = linkedMapOf<String, Client>()
    private val stopped = AtomicBoolean(false)

    val port: Int = server.localPort

    init {
        executor.execute { acceptLoop() }
    }

    fun send(clientId: String, data: String) {
        synchronized(clients) { clients[clientId] }?.outbox?.trySend(OutFrame.Text(data))
    }

    /** 发完已排队的消息后关闭连接。 */
    fun kick(clientId: String) {
        synchronized(clients) { clients[clientId] }?.outbox?.close()
    }

    private fun acceptLoop() {
        while (!stopped.get()) {
            val socket = try {
                server.accept()
            } catch (_: IOException) {
                break
            }
            executor.execute { serve(socket) }
        }
    }

    private fun serve(socket: Socket) {
        var client: Client? = null
        try {
            socket.tcpNoDelay = true
            socket.soTimeout = 10_000
            val input = socket.getInputStream()
            val output = socket.getOutputStream()
            if (!handshake(input, output)) return
            socket.soTimeout = 0

            val created = Client(newId(), socket)
            synchronized(clients) {
                if (clients.size >= MAX_CLIENTS || stopped.get()) return
                clients[created.id] = created
            }
            client = created
            val address = socket.inetAddress?.hostAddress.orEmpty()
            scope.launch { onConnect(created.id, address) }

            val sendFuture = executor.submit { sendLoop(created, output) }
            try {
                receiveLoop(created, input)
            } finally {
                created.outbox.close()
                try {
                    sendFuture.get()
                } catch (_: Exception) {
                }
            }
        } catch (_: IOException) {
        } finally {
            try {
                socket.close()
            } catch (_: IOException) {
            }
            val known = client?.let { c ->
                synchronized(clients) { clients.remove(c.id) != null }
            } == true
            if (known) {
                val id = client.id
                scope.launch { onDisconnect(id) }
            }
        }
    }

    private fun handshake(input: InputStream, output: OutputStream): Boolean {
        val header = ByteArray(MAX_HEADER)
        var n = 0
        // 逐字节读取，避免多读走后面的数据帧
        while (n < 4 || header[n - 4] != '\r'.code.toByte() || header[n - 3] != '\n'.code.toByte() || header[n - 2] != '\r'.code.toByte() || header[n - 1] != '\n'.code.toByte()) {
            if (n >= MAX_HEADER) return false
            val b = input.read()
            if (b < 0) return false
            header[n++] = b.toByte()
        }
        val lines = String(header, 0, n, Charsets.ISO_8859_1).split("\r\n")
        val headers = linkedMapOf<String, String>()
        for (i in 1 until lines.size) {
            val idx = lines[i].indexOf(':')
            if (idx > 0) headers.putIfAbsent(lines[i].substring(0, idx).trim().lowercase(), lines[i].substring(idx + 1).trim())
        }
        val key = headers["sec-websocket-key"]
        val upgrade = headers["upgrade"].orEmpty()
        if (!lines[0].startsWith("GET ") || key.isNullOrEmpty() || !upgrade.equals("websocket", ignoreCase = true)) {
            output.write("HTTP/1.1 426 Upgrade Required\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".toByteArray(Charsets.ISO_8859_1))
            output.flush()
            return false
        }
        val accept = Base64.getEncoder().encodeToString(MessageDigest.getInstance("SHA-1").digest((key + WS_GUID).toByteArray(Charsets.ISO_8859_1)))
        val res = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: $accept\r\n\r\n"
        output.write(res.toByteArray(Charsets.ISO_8859_1))
        output.flush()
        return true
    }

    private fun sendLoop(client: Client, output: OutputStream) {
        try {
            kotlinx.coroutines.runBlocking {
                for (frame in client.outbox) {
                    when (frame) {
                        is OutFrame.Text -> writeFrame(output, 0x1, frame.text.toByteArray(Charsets.UTF_8))
                        is OutFrame.Pong -> writeFrame(output, 0xA, frame.data)
                    }
                }
                if (!client.closed.get()) {
                    try {
                        writeFrame(output, 0x8, byteArrayOf(0x03, 0xE8.toByte()))
                    } catch (_: IOException) {
                    }
                }
            }
        } catch (_: IOException) {
        } catch (_: InterruptedException) {
        } finally {
            try {
                client.socket.close()
            } catch (_: IOException) {
            }
        }
    }

    private fun receiveLoop(client: Client, input: InputStream) {
        var fragType = -1
        var buffer = ByteArrayOutputStream()
        while (!stopped.get()) {
            val b0 = input.read()
            if (b0 < 0) return
            val b1 = input.read()
            if (b1 < 0) return
            val fin = (b0 and 0x80) != 0
            val opcode = b0 and 0x0F
            val masked = (b1 and 0x80) != 0
            if (!masked) return
            var length = (b1 and 0x7F).toLong()
            when (length) {
                126L -> {
                    val ext = ByteArray(2)
                    readFully(input, ext, 2)
                    length = ((ext[0].toInt() and 0xFF) shl 8 or (ext[1].toInt() and 0xFF)).toLong()
                }
                127L -> {
                    val ext = ByteArray(8)
                    readFully(input, ext, 8)
                    var v = 0L
                    for (i in 0 until 8) v = (v shl 8) or (ext[i].toLong() and 0xFFL)
                    if (v < 0L || v > MAX_MESSAGE) throw IOException("消息过大")
                    length = v
                }
            }
            if (length > MAX_MESSAGE) throw IOException("消息过大")
            val mask = ByteArray(4)
            readFully(input, mask, 4)
            val payload = ByteArray(length.toInt())
            if (payload.isNotEmpty()) {
                readFully(input, payload, payload.size)
                for (i in payload.indices) payload[i] = (payload[i].toInt() xor mask[i and 3].toInt()).toByte()
            }

            when (opcode) {
                0x8 -> { // Close
                    client.closed.set(true)
                    return
                }
                0x9 -> { // Ping -> Pong
                    client.outbox.trySend(OutFrame.Pong(payload))
                }
                0xA -> Unit // Pong
                0x1, 0x2 -> {
                    fragType = opcode
                    buffer.reset()
                    if (payload.size > MAX_MESSAGE) throw IOException("消息过大")
                    buffer.write(payload)
                    if (fin) {
                        if (fragType == 0x1) {
                            val text = String(buffer.toByteArray(), Charsets.UTF_8)
                            scope.launch { onMessage(client.id, text) }
                        }
                        fragType = -1
                        buffer.reset()
                    }
                }
                0x0 -> {
                    if (fragType < 0) continue
                    if (buffer.size() + payload.size > MAX_MESSAGE) throw IOException("消息过大")
                    buffer.write(payload)
                    if (fin) {
                        if (fragType == 0x1) {
                            val text = String(buffer.toByteArray(), Charsets.UTF_8)
                            scope.launch { onMessage(client.id, text) }
                        }
                        fragType = -1
                        buffer.reset()
                    }
                }
            }
        }
    }

    private fun readFully(input: InputStream, buf: ByteArray, len: Int) {
        var off = 0
        while (off < len) {
            val n = input.read(buf, off, len - off)
            if (n < 0) throw EOFException()
            off += n
        }
    }

    private fun writeFrame(output: OutputStream, opcode: Int, payload: ByteArray) {
        synchronized(output) {
            output.write(0x80 or (opcode and 0x0F))
            val len = payload.size
            when {
                len < 126 -> output.write(len)
                len <= 65535 -> {
                    output.write(126)
                    output.write((len ushr 8) and 0xFF)
                    output.write(len and 0xFF)
                }
                else -> {
                    output.write(127)
                    val l = len.toLong()
                    for (shift in 56 downTo 0 step 8) output.write(((l ushr shift) and 0xFFL).toInt())
                }
            }
            if (payload.isNotEmpty()) output.write(payload)
            output.flush()
        }
    }

    override fun close() {
        if (!stopped.compareAndSet(false, true)) return
        try {
            server.close()
        } catch (_: IOException) {
        }
        val list = synchronized(clients) { clients.values.toList() }
        for (c in list) {
            c.outbox.close()
            try {
                c.socket.close()
            } catch (_: IOException) {
            }
        }
        executor.shutdownNow()
    }

    companion object {
        private const val MAX_CLIENTS = 16
        private const val MAX_MESSAGE = 4 * 1024 * 1024
        private const val MAX_HEADER = 8192
        private const val WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

        /** 本机可供加入的地址：家用网段在前，Tailscale 其次，虚拟网卡最后。 */
        fun addresses(): List<String> {
            val virtual = listOf("vmware", "virtualbox", "vethernet", "wsl", "docker", "hyper-v", "tun", "tap")
            fun score(ni: NetworkInterface, a: ByteArray): Int {
                val name = "${ni.name} ${ni.displayName.orEmpty()}".lowercase()
                if (virtual.any { it in name }) return 3
                val b0 = a[0].toInt() and 0xFF
                val b1 = a[1].toInt() and 0xFF
                return when {
                    b0 == 192 && b1 == 168 -> 0
                    b0 == 100 && b1 in 64..127 -> 1
                    else -> 2
                }
            }
            val found = mutableListOf<Pair<Int, String>>()
            try {
                val ifs = NetworkInterface.getNetworkInterfaces() ?: return emptyList()
                while (ifs.hasMoreElements()) {
                    val ni = ifs.nextElement()
                    if (!ni.isUp || ni.isLoopback) continue
                    val addrs = ni.inetAddresses
                    while (addrs.hasMoreElements()) {
                        val addr: InetAddress = addrs.nextElement()
                        if (addr !is Inet4Address) continue
                        val b = addr.address
                        val b0 = b[0].toInt() and 0xFF
                        val b1 = b[1].toInt() and 0xFF
                        if (b0 == 127 || (b0 == 169 && b1 == 254)) continue
                        val host = addr.hostAddress ?: continue
                        found += score(ni, b) to host
                    }
                }
            } catch (_: SocketException) {
            }
            return found.sortedBy { it.first }.map { it.second }.distinct()
        }
    }
}
