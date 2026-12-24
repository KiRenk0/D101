package com.aicoc.core

import java.nio.BufferUnderflowException
import java.nio.ByteBuffer

/** 从字体文件里读出名称。支持 ttf、otf 和 ttc（取其中第一个字体）。 */
object FontFile {
    /** @return 不是字体文件时为 null；是字体但没有写名称时为空串 */
    fun name(data: ByteArray): String? = try {
        read(ByteBuffer.wrap(data))
    } catch (_: IndexOutOfBoundsException) {
        null
    } catch (_: BufferUnderflowException) {
        null
    } catch (_: IllegalArgumentException) {
        null
    }

    private fun ByteBuffer.u16(at: Int) = getShort(at).toInt() and 0xFFFF
    private fun ByteBuffer.tag(at: Int) = String(ByteArray(4) { get(at + it) }, Charsets.ISO_8859_1)

    private fun read(b: ByteBuffer): String? {
        val start = if (b.tag(0) == "ttcf") b.getInt(12) else 0
        val kind = b.tag(start)
        if (kind != "OTTO" && kind != "true" && b.getInt(start) != 0x00010000) return null
        val tables = (0 until b.u16(start + 4)).map { start + 12 + it * 16 }
        if (tables.none { b.tag(it) == "cmap" }) return null
        val at = tables.find { b.tag(it) == "name" }?.let { b.getInt(it + 8) } ?: return ""
        val strings = at + b.u16(at + 4)
        var best = ""
        var score = -1
        for (i in 0 until b.u16(at + 2)) {
            val r = at + 6 + i * 12
            val platform = b.u16(r)
            val language = b.u16(r + 4)
            val id = b.u16(r + 6)
            // 完整名称能区分粗细，没有时用字族名；简体中文优先，其次其他中文，再次英文
            if (id != 4 && id != 1 || platform != 3 && platform != 0 && !(platform == 1 && language == 0)) continue
            val s = (if (platform == 3) when (language) { 0x0804 -> 8; 0x0404, 0x0C04, 0x1004, 0x1404 -> 6; 0x0409 -> 4; else -> 2 } else 0) + (if (id == 4) 1 else 0)
            if (s <= score) continue
            val text = ByteArray(b.u16(r + 8)) { b.get(strings + b.u16(r + 10) + it) }.toString(if (platform == 1) Charsets.ISO_8859_1 else Charsets.UTF_16BE).trim()
            if (text.isEmpty()) continue
            best = text
            score = s
        }
        return best
    }
}
