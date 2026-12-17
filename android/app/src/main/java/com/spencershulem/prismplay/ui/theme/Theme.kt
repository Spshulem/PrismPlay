package com.spencershulem.prismplay.ui.theme

import android.os.Build
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext

private val PrismDarkScheme = darkColorScheme(
    primary = Color(0xFF38BDF8),
    onPrimary = Color(0xFF041424),
    secondary = Color(0xFF818CF8),
    background = Color(0xFF080B11),
    surface = Color(0xFF101723),
    surfaceVariant = Color(0xFF192233),
    onBackground = Color(0xFFF3F6FB),
    onSurface = Color(0xFFF3F6FB),
    onSurfaceVariant = Color(0xFF93A1B8)
)

@Composable
fun PrismPlayTheme(
    dynamicColor: Boolean = true,
    content: @Composable () -> Unit
) {
    val context = LocalContext.current
    val scheme = if (dynamicColor && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        dynamicDarkColorScheme(context)
    } else {
        PrismDarkScheme
    }
    MaterialTheme(
        colorScheme = scheme,
        content = content
    )
}
