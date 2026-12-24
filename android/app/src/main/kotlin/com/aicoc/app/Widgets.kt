package com.aicoc.app

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.FlowRowScope
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ButtonGroupDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExposedDropdownMenuAnchorType
import androidx.compose.material3.ExposedDropdownMenuBox
import androidx.compose.material3.ExposedDropdownMenuDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.LoadingIndicator
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialShapes
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.ToggleButton
import androidx.compose.material3.ToggleButtonDefaults
import androidx.compose.material3.toShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.aicoc.core.Character
import kotlinx.coroutines.launch

enum class Look { Primary, Tonal, Outline, Text, Danger }

typealias Option = Pair<String, String>

// ---------- 按钮 ----------

@Composable
fun PlainBtn(text: String, look: Look = Look.Tonal, modifier: Modifier = Modifier, icon: ImageVector? = null, enabled: Boolean = true, loading: Boolean = false, onClick: () -> Unit) {
    val body: @Composable () -> Unit = {
        if (loading) LoadingIndicator(Modifier.size(24.dp), LocalContentColor.current)
        else if (icon != null) Icon(icon, null, Modifier.size(ButtonDefaults.IconSize))
        if (loading || icon != null) Spacer(Modifier.width(ButtonDefaults.IconSpacing))
        Text(text, maxLines = 1)
    }
    val shapes = ButtonDefaults.shapes()
    when (look) {
        Look.Primary -> Button(onClick, shapes, modifier, enabled) { body() }
        Look.Tonal -> FilledTonalButton(onClick, shapes, modifier, enabled) { body() }
        Look.Outline -> OutlinedButton(onClick, shapes, modifier, enabled) { body() }
        Look.Text -> TextButton(onClick, shapes, modifier, enabled) { body() }
        Look.Danger -> Button(onClick, shapes, modifier, enabled, ButtonDefaults.buttonColors(MaterialTheme.colorScheme.error, MaterialTheme.colorScheme.onError)) { body() }
    }
}

/** 执行期间不能重复点击；出错时提示用户。任务属于所在页面，切换标签不会中断。 */
@Composable
fun Btn(text: String, look: Look = Look.Tonal, icon: ImageVector? = null, modifier: Modifier = Modifier, busy: String? = null, enabled: Boolean = true, onClick: suspend () -> Unit) {
    val screen = LocalScreen.current
    var running by remember { mutableStateOf(false) }
    PlainBtn(if (running && busy != null) busy else text, look, modifier, icon, enabled && !running, running && busy != null) {
        running = true
        screen.scope.launch {
            try {
                screen.app.guard(onClick)
            } finally {
                running = false
            }
        }
    }
}

@Composable
fun IconBtn(icon: ImageVector, label: String, modifier: Modifier = Modifier, enabled: Boolean = true, onClick: () -> Unit) =
    IconButton(onClick, IconButtonDefaults.shapes(), modifier, enabled) { Icon(icon, label) }

/** 顶栏右侧的更多菜单。 */
@Composable
fun MoreMenu(label: String, items: List<Pair<String, suspend () -> Unit>>) {
    val screen = LocalScreen.current
    var open by remember { mutableStateOf(false) }
    Box {
        IconBtn(Icons.More, label) { open = true }
        DropdownMenu(open, { open = false }) {
            for ((text, act) in items) DropdownMenuItem({ Text(text) }, {
                open = false
                screen.task(act)
            })
        }
    }
}

// ---------- 选择 ----------

/** 相连的切换按钮组。fill 时平分宽度且等高，否则可以横向滑动。 */
@Composable
fun Segments(options: List<Option>, value: String, modifier: Modifier = Modifier, fill: Boolean = true, onChange: (String) -> Unit) {
    // 选项多时收窄留白，四个字的名称才放得进一行
    val side = if (fill && options.size > 3) 4.dp else 12.dp
    Row((if (fill) modifier.fillMaxWidth().height(IntrinsicSize.Min) else modifier.horizontalScroll(rememberScrollState())), Arrangement.spacedBy(ButtonGroupDefaults.ConnectedSpaceBetween)) {
        options.forEachIndexed { i, (id, label) ->
            val shapes = when (i) {
                0 -> ButtonGroupDefaults.connectedLeadingButtonShapes()
                options.lastIndex -> ButtonGroupDefaults.connectedTrailingButtonShapes()
                else -> ButtonGroupDefaults.connectedMiddleButtonShapes()
            }
            ToggleButton(id == value, { if (id != value) onChange(id) }, if (fill) Modifier.weight(1f).fillMaxHeight() else Modifier, shapes = shapes, colors = ToggleButtonDefaults.colors(containerColor = MaterialTheme.colorScheme.surfaceContainerHighest), contentPadding = PaddingValues(horizontal = side, vertical = 8.dp)) {
                Text(label, maxLines = 2, textAlign = TextAlign.Center, style = MaterialTheme.typography.labelLarge)
            }
        }
    }
}

@Composable
fun Pick(label: String, options: List<Option>, value: String, modifier: Modifier = Modifier, onChange: (String) -> Unit) {
    var open by remember { mutableStateOf(false) }
    ExposedDropdownMenuBox(open, { open = it }, modifier.fillMaxWidth()) {
        OutlinedTextField(
            options.find { it.first == value }?.second ?: options.firstOrNull()?.second.orEmpty(), {}, Modifier.fillMaxWidth().menuAnchor(ExposedDropdownMenuAnchorType.PrimaryNotEditable),
            readOnly = true, singleLine = true, label = { Text(label) }, trailingIcon = { ExposedDropdownMenuDefaults.TrailingIcon(open) },
        )
        DropdownMenu(open, { open = false }, Modifier.exposedDropdownSize()) {
            for ((id, text) in options) DropdownMenuItem({ Text(text) }, {
                open = false
                if (id != value) onChange(id)
            })
        }
    }
}

/** 放在工具行里的小型下拉选择。 */
@Composable
fun ChipPick(label: String, options: List<Option>, value: String, onChange: (String) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        FilterChip(false, { open = true }, { Text(options.find { it.first == value }?.second ?: label) }, Modifier.semantics { contentDescription = label }, trailingIcon = { Icon(Icons.Down, null, Modifier.size(18.dp)) })
        DropdownMenu(open, { open = false }) {
            for ((id, text) in options) DropdownMenuItem({ Text(text) }, {
                open = false
                onChange(id)
            })
        }
    }
}

@Composable
fun CheckRow(label: String, on: Boolean, modifier: Modifier = Modifier, onChange: (Boolean) -> Unit) =
    Row(modifier.toggleable(on, role = Role.Checkbox, onValueChange = onChange).padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Checkbox(on, null, Modifier.padding(8.dp))
        Text(label)
    }

@Composable
fun SwitchRow(label: String, hint: String, on: Boolean, onChange: (Boolean) -> Unit) =
    Row(Modifier.fillMaxWidth().toggleable(on, role = Role.Switch, onValueChange = onChange).padding(vertical = 4.dp), Arrangement.spacedBy(16.dp), Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(label, style = MaterialTheme.typography.bodyLarge)
            Muted(hint)
        }
        Switch(on, null)
    }

// ---------- 输入 ----------

@Composable
fun Field(
    label: String, value: String, modifier: Modifier = Modifier, hint: String? = null, placeholder: String? = null, max: Int = 200, lines: Int = 1,
    secret: Boolean = false, keyboard: KeyboardType = KeyboardType.Text, story: Boolean = false, onChange: (String) -> Unit,
) = OutlinedTextField(
    value, { onChange(it.take(max)) }, modifier.fillMaxWidth(), textStyle = LocalTextStyle.current.let { if (story) it.story() else it }, label = { Text(label) }, placeholder = placeholder?.let { { Text(it) } }, supportingText = hint?.let { { Text(it) } },
    singleLine = lines == 1, minLines = lines, maxLines = if (lines == 1) 1 else 14, visualTransformation = if (secret) PasswordVisualTransformation() else VisualTransformation.None,
    keyboardOptions = KeyboardOptions(keyboardType = if (secret) KeyboardType.Password else keyboard, autoCorrectEnabled = if (secret || keyboard == KeyboardType.Uri) false else null),
)

/** 离开输入框或页面时才写回，用于直接改数据库的字段。 */
@Composable
fun LateField(label: String, value: String, modifier: Modifier = Modifier, hint: String? = null, max: Int = 20000, lines: Int = 1, story: Boolean = false, onDone: (String) -> Unit) {
    var text by rememberSaveable(value) { mutableStateOf(value) }
    var had by remember { mutableStateOf(false) }
    Field(label, text, modifier.onFocusChanged {
        if (had && !it.isFocused && text != value) onDone(text)
        had = it.isFocused
    }, hint, max = max, lines = lines, story = story) { text = it }
}

/** 紧凑的数字框。获得焦点时全选，方便直接改写。 */
@Composable
fun NumBox(label: String, value: Int, modifier: Modifier = Modifier, range: IntRange = 0..999, onChange: (Int) -> Unit) {
    var text by remember { mutableStateOf(TextFieldValue(value.toString())) }
    var focused by remember { mutableStateOf(false) }
    LaunchedEffect(value, focused) {
        if (!focused && text.text != value.toString()) text = TextFieldValue(value.toString())
        if (focused) text = text.copy(selection = TextRange(0, text.text.length))
    }
    val c = MaterialTheme.colorScheme
    BasicTextField(
        text,
        {
            val digits = (if (range.first < 0 && it.text.startsWith('-')) "-" else "") + it.text.filter { ch -> ch in '0'..'9' }.take(7)
            val changed = digits != text.text
            text = it.copy(text = digits, selection = if (digits == it.text) it.selection else TextRange(digits.length))
            if (changed) onChange((digits.toIntOrNull() ?: 0).coerceIn(range))
        },
        modifier.widthIn(min = 60.dp).height(44.dp).onFocusChanged { focused = it.isFocused }.semantics { contentDescription = label }
            .clip(MaterialTheme.shapes.small).background(c.surfaceContainerHighest).border(if (focused) 2.dp else 1.dp, if (focused) c.primary else c.outlineVariant, MaterialTheme.shapes.small),
        textStyle = MaterialTheme.typography.titleMedium.copy(color = c.onSurface, textAlign = TextAlign.Center, fontFamily = MaterialTheme.typography.bodyLarge.fontFamily),
        // 数字键盘不一定有负号
        keyboardOptions = KeyboardOptions(keyboardType = if (range.first < 0) KeyboardType.Ascii else KeyboardType.Number), singleLine = true, cursorBrush = SolidColor(c.primary),
        decorationBox = { Box(Modifier.padding(horizontal = 6.dp), Alignment.Center) { it() } },
    )
}

// ---------- 文字 ----------

@Composable
fun Muted(text: String, modifier: Modifier = Modifier, align: TextAlign? = null) = Text(text, modifier, MaterialTheme.colorScheme.onSurfaceVariant, textAlign = align, style = MaterialTheme.typography.bodySmall)

/** 一组短语，换行只发生在短语之间，不会把“外貌 45”拆开。 */
@Composable
fun Terms(list: List<String>, modifier: Modifier = Modifier) = FlowRow(modifier, Arrangement.spacedBy(16.dp)) { for (x in list) Text(x) }

@Composable
fun Strong(text: String, modifier: Modifier = Modifier) = Text(text, modifier, fontWeight = FontWeight.SemiBold, style = MaterialTheme.typography.bodyMedium)

private val emphasis = Regex("\\*\\*([^*\\n]+)\\*\\*|\\*([^*\\n]+)\\*")

/** 模型常用 **粗体** 和 *斜体*，其余标记原样显示。 */
fun rich(s: String): AnnotatedString = buildAnnotatedString {
    var at = 0
    for (m in emphasis.findAll(s)) {
        append(s, at, m.range.first)
        val (bold, italic) = m.destructured
        if (bold.isNotEmpty()) withStyle(SpanStyle(fontWeight = FontWeight.Bold)) { append(bold) } else withStyle(SpanStyle(fontStyle = FontStyle.Italic)) { append(italic) }
        at = m.range.last + 1
    }
    append(s, at, s.length)
}

@Composable
fun Rich(text: String, style: TextStyle = MaterialTheme.typography.bodyLarge) = Text(remember(text) { rich(text) }, style = style.story())

// ---------- 容器 ----------

/** 可滚动的页面主体，内容居中且不会过宽。 */
@Composable
fun Body(pad: PaddingValues, spacing: Dp = 16.dp, content: LazyListScope.() -> Unit) = Box(Modifier.fillMaxSize(), Alignment.TopCenter) {
    LazyColumn(
        // 顶部留白放在外面，吸顶的内容才会停在标题栏下方
        Modifier.widthIn(max = 840.dp).fillMaxSize().padding(top = pad.calculateTopPadding()),
        contentPadding = PaddingValues(16.dp, 8.dp, 16.dp, pad.calculateBottomPadding() + 24.dp),
        verticalArrangement = Arrangement.spacedBy(spacing),
        content = content,
    )
}

@Composable
fun Panel(title: String? = null, modifier: Modifier = Modifier, right: (@Composable () -> Unit)? = null, content: @Composable ColumnScope.() -> Unit) =
    Surface(modifier.fillMaxWidth(), MaterialTheme.shapes.largeIncreased, MaterialTheme.colorScheme.surfaceContainerLow, MaterialTheme.colorScheme.onSurface) {
        Column(Modifier.padding(16.dp), Arrangement.spacedBy(12.dp)) {
            if (title != null) Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                Text(title, Modifier.weight(1f), style = MaterialTheme.typography.titleMediumEmphasized)
                right?.invoke()
            }
            content()
        }
    }

/** 左侧带强调条的提示块。 */
@Composable
fun Note(modifier: Modifier = Modifier, mark: Color = LocalCoc.current.mark, content: @Composable ColumnScope.() -> Unit) =
    Surface(modifier.fillMaxWidth(), MaterialTheme.shapes.medium, MaterialTheme.colorScheme.surfaceContainerHigh, MaterialTheme.colorScheme.onSurface) {
        Row(Modifier.height(IntrinsicSize.Min)) {
            Box(Modifier.width(5.dp).fillMaxHeight().background(mark))
            Column(Modifier.weight(1f).padding(14.dp, 10.dp), Arrangement.spacedBy(6.dp), content = content)
        }
    }

@Composable
fun Tile(modifier: Modifier = Modifier, color: Color = MaterialTheme.colorScheme.surfaceContainerHigh, content: @Composable ColumnScope.() -> Unit) =
    Surface(modifier.fillMaxWidth(), MaterialTheme.shapes.medium, color, if (color == MaterialTheme.colorScheme.secondaryContainer) MaterialTheme.colorScheme.onSecondaryContainer else MaterialTheme.colorScheme.onSurface) { Column(Modifier.padding(14.dp, 10.dp), Arrangement.spacedBy(6.dp), content = content) }

@Composable
fun ListCard(onClick: () -> Unit, modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) =
    Card(onClick, modifier.fillMaxWidth(), shape = MaterialTheme.shapes.largeIncreased, colors = CardDefaults.cardColors(MaterialTheme.colorScheme.surfaceContainerLow, MaterialTheme.colorScheme.onSurface)) {
        Column(Modifier.padding(16.dp, 12.dp), Arrangement.spacedBy(2.dp), content = content)
    }

@Composable
fun Empty(text: String, modifier: Modifier = Modifier, action: @Composable () -> Unit = {}) =
    Column(modifier.fillMaxWidth().padding(24.dp, 40.dp), Arrangement.spacedBy(16.dp), Alignment.CenterHorizontally) {
        Box(Modifier.size(72.dp).clip(MaterialShapes.Cookie9Sided.toShape()).background(MaterialTheme.colorScheme.secondaryContainer), Alignment.Center) {
            Icon(Icons.Dice, null, Modifier.size(32.dp), MaterialTheme.colorScheme.onSecondaryContainer)
        }
        Text(text, textAlign = TextAlign.Center, color = MaterialTheme.colorScheme.onSurfaceVariant)
        action()
    }

@Composable
fun Loading(text: String? = null, modifier: Modifier = Modifier) = Row(modifier, Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
    LoadingIndicator(Modifier.size(32.dp))
    if (text != null) Muted(text)
}

@Composable
fun Buttons(modifier: Modifier = Modifier, content: @Composable FlowRowScope.() -> Unit) =
    FlowRow(modifier, Arrangement.spacedBy(8.dp), Arrangement.spacedBy(4.dp), itemVerticalAlignment = Alignment.CenterVertically, content = content)

@Composable
fun Fold(title: String, content: @Composable ColumnScope.() -> Unit) {
    var open by rememberSaveable(title) { mutableStateOf(false) }
    val angle by animateFloatAsState(if (open) 180f else 0f, MaterialTheme.motionScheme.fastSpatialSpec(), label = "fold")
    Column(Modifier.fillMaxWidth()) {
        Row(Modifier.fillMaxWidth().clip(MaterialTheme.shapes.medium).clickable(onClickLabel = if (open) "收起" else "展开") { open = !open }.padding(8.dp, 12.dp), verticalAlignment = Alignment.CenterVertically) {
            Strong(title, Modifier.weight(1f))
            Icon(Icons.Down, null, Modifier.rotate(angle))
        }
        AnimatedVisibility(open) { Column(Modifier.padding(8.dp), Arrangement.spacedBy(12.dp), content = content) }
    }
}

/** 等宽网格，列数随宽度变化。 */
@Composable
fun <T> Grid(items: List<T>, min: Dp, modifier: Modifier = Modifier, gap: Dp = 8.dp, cell: @Composable (T) -> Unit) = BoxWithConstraints(modifier.fillMaxWidth()) {
    val columns = maxOf(1, ((maxWidth + gap) / (min + gap)).toInt())
    Column(verticalArrangement = Arrangement.spacedBy(gap)) {
        for (row in items.chunked(columns)) Row(Modifier.height(IntrinsicSize.Max), Arrangement.spacedBy(gap)) {
            for (x in row) Box(Modifier.weight(1f).fillMaxHeight(), propagateMinConstraints = true) { cell(x) }
            repeat(columns - row.size) { Spacer(Modifier.weight(1f)) }
        }
    }
}

@Composable
fun StatBox(label: String, foot: String? = null, onClick: (() -> Unit)? = null, value: @Composable () -> Unit) {
    val body: @Composable () -> Unit = {
        Column(Modifier.padding(6.dp, 8.dp), Arrangement.spacedBy(2.dp), Alignment.CenterHorizontally) {
            Text(label, style = MaterialTheme.typography.labelMedium, maxLines = 1)
            value()
            if (foot != null) Muted(foot)
        }
    }
    val color = MaterialTheme.colorScheme.surfaceContainerHigh
    if (onClick == null) Surface(shape = MaterialTheme.shapes.medium, color = color, contentColor = MaterialTheme.colorScheme.onSurface, content = body) else Surface(onClick, shape = MaterialTheme.shapes.medium, color = color, contentColor = MaterialTheme.colorScheme.onSurface, content = body)
}

@Composable
fun BigNum(text: String) = Text(text, style = MaterialTheme.typography.titleLarge.copy(fontFamily = MaterialTheme.typography.bodyLarge.fontFamily), fontWeight = FontWeight.SemiBold)

fun halfFifth(v: Int) = "${v / 2} / ${v / 5}"

@Composable
fun Avatar(c: Character, size: Dp = 48.dp) {
    val image = remember(c.avatar) { c.avatar?.let(::decodeAvatar)?.asImageBitmap() }
    val shape = MaterialShapes.Cookie12Sided.toShape()
    if (image != null) Image(image, null, Modifier.size(size).clip(shape), contentScale = ContentScale.Crop)
    else Box(Modifier.size(size).clip(shape).background(MaterialTheme.colorScheme.primaryContainer), Alignment.Center) {
        Text(c.name.take(1), color = MaterialTheme.colorScheme.onPrimaryContainer, style = if (size > 40.dp) MaterialTheme.typography.titleLarge else MaterialTheme.typography.titleMedium, overflow = TextOverflow.Clip)
    }
}

@Composable
fun Notes(title: String, lines: List<String>) {
    if (lines.isEmpty()) return
    Note {
        Strong(title)
        for (l in lines) Text("· $l", style = MaterialTheme.typography.bodyMedium)
    }
}
