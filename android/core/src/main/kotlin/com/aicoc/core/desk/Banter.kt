package com.aicoc.core

import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

@Serializable
enum class PaceLength {
    @SerialName("normal") Normal,
    @SerialName("short") Short,
    @SerialName("long") Long,
}

/** AI 队友的话多话少：最多一人、只在被点名时开口、最多两人。 */
@Serializable
enum class PaceMates {
    @SerialName("normal") Normal,
    @SerialName("quiet") Quiet,
    @SerialName("lively") Lively,
}

@Serializable
enum class PaceStop {
    @SerialName("normal") Normal,
    @SerialName("often") Often,
    @SerialName("rare") Rare,
}

/** 开桌约定里的节奏。全部为默认值时不写进存档，也不改变提示词。 */
@Serializable
data class Pace(
    @EncodeDefault(EncodeDefault.Mode.NEVER) val length: PaceLength = PaceLength.Normal,
    @EncodeDefault(EncodeDefault.Mode.NEVER) val mates: PaceMates = PaceMates.Normal,
    @EncodeDefault(EncodeDefault.Mode.NEVER) val stop: PaceStop = PaceStop.Normal,
) {
    /** 写给主持人的说明；没有特别约定时为空。 */
    fun forKp(): String {
        val lines = mutableListOf<String>()
        if (length == PaceLength.Short) lines += "- 叙述从简，每次大约 50–120 字。"
        if (length == PaceLength.Long) lines += "- 叙述可以细一些，每次大约 200–500 字。"
        if (stop == PaceStop.Often) lines += "- 多停下来：一出现需要玩家选择或反应的地方就停，不要连着推进。"
        if (stop == PaceStop.Rare) lines += "- 过场可以连续推进；遇到危险、重要选择或有人要对玩家说话时仍要停下。"
        return if (lines.isEmpty()) "" else "# 节奏\n玩家事先约定的节奏，与前面的字数建议不同时以这里为准。\n${lines.joinToString("\n")}"
    }
}

/** 谁该接话。只看文字，不请求模型。 */
object Banter {
    /** AI 队友这时没有话要说时的回答 */
    const val SILENCE = "【沉默】"

    private val separator = Regex("[$WS·・•.]+")
    private val chinese = Regex("[\u4e00-\u9fff]{3,4}")
    private val everyone = Regex("(?:你们|大家|各位)[^。！!\n]*[？?]")

    /** 可以用来叫这个人的称呼：全名、外文名的各部分、中文名去掉姓。 */
    fun aliases(name: String): List<String> {
        val full = name.trim()
        val all = listOf(full) + full.split(separator) + if (chinese.matches(full)) listOf(full.takeLast(2)) else emptyList()
        return all.filter { it.length >= 2 }.distinct()
    }

    /**
     * 这些话点到了哪些队友，按被提到的先后排列。问“大家”时是所有人。
     * @param mates 座位编号和名字
     */
    fun called(mates: List<Pair<String, String>>, said: List<String>): List<String> {
        val text = said.joinToString("\n")
        if (everyone.containsMatchIn(text)) return mates.map { it.first }
        return mates.mapNotNull { (id, name) -> aliases(name).map { text.indexOf(it) }.filter { it >= 0 }.minOrNull()?.let { id to it } }
            .sortedBy { it.second }.map { it.first }
    }

    /**
     * 没人被点名时，最久没说话的先开口；同样久的按座位顺序。
     * @param speakers 全部发言者，按先后排列
     */
    fun waiting(mates: List<String>, speakers: List<String>, count: Int): List<String> = mates.sortedBy { speakers.lastIndexOf(it) }.take(count)

    /** 模型表示没有话要说。 */
    fun silent(text: String): Boolean = text.trim().trim('【', '】', '[', ']', '（', '）', '(', ')', '。', '.', '…').let { it.isEmpty() || it == "沉默" }

    /** 已经几轮没有开口、而别人在说话的真人玩家。主持人会自然地给他们一个机会。 */
    fun quiet(speakers: List<String>, players: List<String>, rounds: Int = 3): List<String> {
        var turn = 0
        val last = players.associateWithTo(HashMap()) { 0 }
        speakers.forEachIndexed { i, who ->
            if (who != Seat.KP) {
                if (who in last) last[who] = turn
            } else if (i > 0 && speakers[i - 1] != Seat.KP) turn++
        }
        return players.filter { p -> turn - last.getValue(p) >= rounds && players.any { last.getValue(it) > last.getValue(p) } }
    }
}
