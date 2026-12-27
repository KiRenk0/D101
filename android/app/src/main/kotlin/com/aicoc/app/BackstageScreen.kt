package com.aicoc.app

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.aicoc.core.Consequence
import com.aicoc.core.ConsequenceWhen
import com.aicoc.core.Ledger
import com.aicoc.core.Standing
import com.aicoc.core.play.HostTable
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObjectBuilder
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** 幕后：后果与口碑。玩家打开前由入口先提示剧透。 */
class BackstageScreen(app: AppModel, private val host: HostTable) : Screen(app) {
    override val title = "幕后"
    private var tick by mutableIntStateOf(0)
    private val state by derivedStateOf { tick.let { host.session.state } }

    init {
        scope.launch { host.changes.collect { tick++ } }
    }

    private suspend fun act(name: String, build: JsonObjectBuilder.() -> Unit) {
        host.session.act(name, buildJsonObject(build))
    }

    @Composable
    override fun Content(pad: PaddingValues) {
        val s = state
        val consequences = s.consequences.sortedWith(compareBy({ it.item.done }, { !Ledger.due(s, it.item) }))
        Body(pad, 12.dp) {
            item("hint") { Muted("只有 KP 知道。AI 主持会自己记，你可以改正。") }
            item("c-head") { Head("后果") { Btn("添加", icon = Icons.Add, modifier = Modifier.semantics { contentDescription = "添加后果" }) { edit(null) } } }
            items(consequences, { it.item.id }) { e ->
                val c = e.item
                Panel {
                    if (Ledger.due(s, c)) Text("可以兑现了", color = LocalCoc.current.mark, fontWeight = FontWeight.SemiBold) else if (c.done) Muted("已兑现")
                    Story(Ledger.line(c))
                    Buttons {
                        if (!c.done) Btn("已兑现") { act("consequence") { put("action", "done"); put("id", c.id) } }
                        Btn("修改", Look.Text) { edit(c) }
                        IconBtn(Icons.Delete, "取消后果：${c.effect}") { task { act("consequence") { put("action", "cancel"); put("id", c.id) } } }
                    }
                }
            }
            if (consequences.isEmpty()) item("c-none") { Muted("还没有记下什么后果。") }
            item("s-head") { Head("各方态度") { Btn("改变态度", icon = Icons.Add) { change(null) } } }
            items(s.standings, { it.item.id }) { e ->
                val x = e.item
                Tile {
                    Text("${Ledger.line(x)}${if (x.shown) "" else "（玩家不知道）"}")
                    Buttons {
                        Btn("改变", modifier = Modifier.semantics { contentDescription = "改变${x.name}的态度" }) { change(x) }
                        IconBtn(Icons.Delete, "删掉${x.name}的口碑") { task { act("standing") { put("who", x.id); put("remove", true) } } }
                    }
                }
            }
        }
    }

    @Composable
    private fun Head(text: String, action: @Composable () -> Unit) = Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
        Strong(text, Modifier.weight(1f))
        action()
    }

    private suspend fun edit(old: Consequence?) {
        var cause by mutableStateOf(old?.cause.orEmpty())
        var effect by mutableStateOf(old?.effect.orEmpty())
        var knows by mutableStateOf(old?.knows.orEmpty())
        var at by mutableStateOf(old?.at.orEmpty())
        var time by mutableStateOf(
            when (old?.whenever) {
                ConsequenceWhen.Scene -> "scene"
                ConsequenceWhen.NextGame -> "next_game"
                else -> "later"
            },
        )
        FormScreen(app, if (old == null) "添加后果" else "修改后果", "", "保存", submit = {
            act("consequence") {
                put("action", if (old == null) "add" else "edit")
                put("id", old?.id.orEmpty())
                put("cause", cause)
                put("effect", effect)
                put("knows", knows)
                put("when", time)
                put("at", at)
            }
        }) {
            Field("玩家做了什么", cause, placeholder = "例如：烧掉账本", max = 200, lines = 2) { cause = it }
            Field("之后会怎样", effect, placeholder = "例如：沈医生拒绝再给你们看诊", max = 300, lines = 2) { effect = it }
            Field("谁知道这件事", knows, placeholder = "不知道的人不会有反应", max = 200) { knows = it }
            Pick("什么时候", listOf("later" to "合适的时候", "scene" to "到某个地点时", "next_game" to "下一局"), time) { time = it }
            if (time == "scene") Field("兑现地点", at, max = 60) { at = it }
        }.ask()
    }

    private suspend fun change(old: Standing?) {
        var who by mutableStateOf("")
        var place by mutableStateOf(old?.place.orEmpty())
        var reason by mutableStateOf("")
        var heard by mutableStateOf("")
        var by by mutableStateOf("1")
        var shown by mutableStateOf(old?.shown == true)
        FormScreen(app, if (old == null) "改变态度" else "${old.name}的态度", "", "保存", submit = {
            act("standing") {
                put("who", old?.id ?: who)
                put("place", place)
                put("change", by.toInt())
                put("reason", reason)
                put("heard", heard)
                put("shown", shown)
            }
        }) {
            if (old == null) {
                Field("人物或势力", who, max = 60) { who = it }
                Field("所在地点", place, placeholder = "同名势力在各地分别计算", max = 60) { place = it }
            }
            Pick("态度变化", listOf("2" to "好了很多", "1" to "好一些", "-1" to "差一些", "-2" to "差了很多"), by) { by = it }
            Field("因为什么", reason, max = 200) { reason = it }
            Field("对方怎么知道的", heard, placeholder = "例如：亲眼看见、听护工说起", max = 100) { heard = it }
            if (old?.shown != true) CheckRow("玩家看得出来（原因也会显示）", shown, Modifier.fillMaxWidth()) { shown = it }
        }.ask()
    }
}
