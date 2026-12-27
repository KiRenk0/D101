package com.aicoc.core

import kotlinx.serialization.Serializable

/**
 * 要朗读的一段话。
 * @param role kp、座位编号，或 npc:名字；同一角色的嗓音始终相同
 */
@Serializable
data class SpeechLine(val role: String, val text: String)

/** 朗读什么、用什么嗓音。播放由各端的系统语音负责。 */
object Speech {
    private val pitches = intArrayOf(-6, -4, -2, 2, 4, 6)
    private val link = Regex("""\[([^\]\n]*)\]\([^)\n]*\)""")
    private val mark = Regex("""[*_`#>~|]+""")
    private val space = Regex("""[ \t]+""")
    private val sentence = Regex("""[^。！？!?；;…\n]+[。！？!?；;…]*[”’」』）)]*|[。！？!?；;…]+""")

    /** 公用扬声器只读所有人都看得到的内容。私密内容、暗骰和场外发言不读；真人玩家自己说的话也不用再读一遍。 */
    fun of(e: GameEvent, seats: List<Seat>): SpeechLine? {
        if (e.vis != Visibility.Public) return null
        val (role, text) = when {
            e is MessageEvent && e.channel == Channel.Narration -> Seat.KP to e.text
            e is MessageEvent && e.channel == Channel.Npc -> "npc:${e.speaker}" to e.text
            e is MessageEvent && (e.channel == Channel.Say || e.channel == Channel.Action) && seats.find { it.id == e.by }?.control == Control.Ai -> e.by to e.text
            e is SceneEvent -> Seat.KP to "${e.title}。${e.description}"
            else -> "" to ""
        }
        return clean(text).takeIf { it.isNotEmpty() }?.let { SpeechLine(role, it) }
    }

    /** 去掉排版符号，换行当作停顿。 */
    fun clean(text: String): String {
        val plain = space.replace(mark.replace(link.replace(text.replace("\r\n", "\n").replace('\r', '\n'), "$1"), ""), " ")
        return plain.split('\n').map { it.trim() }.filter { it.isNotEmpty() }.joinToString("\n")
    }

    /** 按句子分段，每段不太长，打断时停得快。 */
    fun split(text: String, max: Int = 120): List<String> {
        val parts = mutableListOf<String>()
        var now = ""
        for (m in sentence.findAll(text)) {
            val one = m.value.trim()
            if (one.isEmpty()) continue
            if (now.isNotEmpty() && now.length + one.length > max) {
                parts += now
                now = ""
            }
            now += one
            while (now.length > max) {
                parts += now.substring(0, max)
                now = now.substring(max)
            }
        }
        if (now.isNotEmpty()) parts += now
        return parts
    }

    /** 音高，-10 到 10。主持人用原声，其他角色按名字固定一个，各设备相同。 */
    fun pitch(role: String): Int {
        if (role == Seat.KP) return 0
        var hash = 2166136261L
        for (c in role) hash = ((hash xor c.code.toLong()) * 16777619L) and 0xffffffffL
        return pitches[(hash % pitches.size).toInt()]
    }
}
