package com.asray.asraysplit.ui.components

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.DatePicker
import androidx.compose.material3.DatePickerDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberDatePickerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.asray.asraysplit.core.money.CurrencyCode
import com.asray.asraysplit.core.money.Money
import com.asray.asraysplit.core.money.MoneyParser
import com.asray.asraysplit.ui.theme.IosType
import com.asray.asraysplit.ui.theme.Theme
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneOffset

/** Borderless inline text field used inside grouped rows (SwiftUI `TextField` in a `Form`). */
@Composable
fun InlineField(
    value: String, onValueChange: (String) -> Unit, placeholder: String, modifier: Modifier = Modifier,
    style: TextStyle = IosType.body, keyboardType: KeyboardType = KeyboardType.Text, align: TextAlign = TextAlign.Start, singleLine: Boolean = true,
) {
    val c = Theme.colors
    BasicTextField(
        value, onValueChange, modifier, singleLine = singleLine, textStyle = style.copy(color = c.label, textAlign = align),
        cursorBrush = SolidColor(c.brand), keyboardOptions = KeyboardOptions(keyboardType = keyboardType),
        decorationBox = { inner ->
            androidx.compose.foundation.layout.Box(contentAlignment = if (align == TextAlign.End) Alignment.CenterEnd else Alignment.CenterStart) {
                if (value.isEmpty()) Text(placeholder, style = style.copy(textAlign = align), color = c.tertiaryLabel, modifier = Modifier.fillMaxWidth())
                inner()
            }
        },
    )
}

@Composable
fun FieldRow(title: String? = null, content: @Composable () -> Unit) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        if (title != null) { Text(title, style = IosType.body, color = Theme.colors.label, modifier = Modifier.weight(1f)) }
        androidx.compose.foundation.layout.Box(if (title != null) Modifier.widthIn(min = 120.dp, max = 220.dp) else Modifier.weight(1f)) { content() }
    }
}

/**
 * Amount entry in minor units (iOS `MoneyField`). Keeps the typed text, parses with the device locale, and reports
 * null while the text isn't a valid amount for the currency.
 */
@Composable
fun MoneyField(title: String, minorUnits: Long?, currency: CurrencyCode, allowNegative: Boolean = false, modifier: Modifier = Modifier, onChange: (Long?) -> Unit) {
    val parser = remember { MoneyParser() }
    var text by remember(currency) { mutableStateOf(minorUnits?.let { parser.editableString(Money(it, currency)) } ?: "") }
    LaunchedEffect(minorUnits) {
        val parsed = runCatching { parser.parse(text, currency, allowNegative).minorUnits }.getOrNull()
        if (parsed != minorUnits) text = minorUnits?.let { parser.editableString(Money(it, currency)) } ?: ""
    }
    FieldRow(title) {
        InlineField(text, { new ->
            text = new
            onChange(if (new.isBlank()) null else runCatching { parser.parse(new, currency, allowNegative).minorUnits }.getOrNull())
        }, Money(0, currency).formatted(), modifier, keyboardType = KeyboardType.Decimal, align = TextAlign.End)
    }
}

@Composable
fun ToggleRow(title: String, checked: Boolean, subtitle: String? = null, onChange: (Boolean) -> Unit) {
    val c = Theme.colors
    ListRow(title, subtitle = subtitle, onClick = { onChange(!checked) }, trailing = {
        Switch(checked, onChange, colors = SwitchDefaults.colors(checkedTrackColor = Color(0xFF34C759), checkedThumbColor = Color.White, uncheckedTrackColor = c.surfaceRaised, uncheckedBorderColor = Color.Transparent, uncheckedThumbColor = Color.White))
    })
}

/** iOS `Picker` row that opens a menu of options. */
@Composable
fun <T> PickerRow(title: String, selection: T, options: List<T>, label: (T) -> String, onSelect: (T) -> Unit) {
    var open by remember { mutableStateOf(false) }
    androidx.compose.foundation.layout.Box {
        ListRow(title, value = label(selection), chevron = true, onClick = { open = true })
        DropdownMenu(open, { open = false }) {
            options.forEach { option -> DropdownMenuItem(text = { Text(label(option)) }, onClick = { onSelect(option); open = false }) }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DateRow(title: String, date: LocalDate, onChange: (LocalDate) -> Unit) {
    val c = Theme.colors
    var open by remember { mutableStateOf(false) }
    ListRow(title, onClick = { open = true }, trailing = {
        Text(Dates.abbreviated(date), style = IosType.body, color = c.label,
            modifier = Modifier.clickable { open = true }.padding(horizontal = 10.dp, vertical = 6.dp))
    })
    if (open) {
        val state = rememberDatePickerState(initialSelectedDateMillis = date.atStartOfDay().toInstant(ZoneOffset.UTC).toEpochMilli())
        DatePickerDialog(onDismissRequest = { open = false }, confirmButton = {
            TextButton({ state.selectedDateMillis?.let { onChange(Instant.ofEpochMilli(it).atZone(ZoneOffset.UTC).toLocalDate()) }; open = false }) { Text("Done") }
        }) { DatePicker(state) }
    }
}
