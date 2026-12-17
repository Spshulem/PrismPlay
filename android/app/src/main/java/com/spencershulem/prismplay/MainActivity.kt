package com.spencershulem.prismplay

import android.content.pm.ActivityInfo
import android.os.Build
import android.os.Bundle
import android.view.KeyEvent
import android.view.MotionEvent
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import com.spencershulem.prismplay.ui.PrismPlayRoot
import com.spencershulem.prismplay.ui.PrismPlayViewModel
import com.spencershulem.prismplay.ui.theme.PrismPlayTheme

class MainActivity : ComponentActivity() {
    private val viewModel: PrismPlayViewModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        configureDisplayForStreaming()

        setContent {
            PrismPlayTheme {
                PrismPlayRoot(viewModel = viewModel)
            }
        }
    }

    private fun configureDisplayForStreaming() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            window.colorMode = ActivityInfo.COLOR_MODE_HDR
        }
        val currentDisplay = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) display else null
        val bestMode = currentDisplay?.supportedModes?.maxByOrNull { it.refreshRate }
        if (bestMode != null) {
            val lp = window.attributes
            lp.preferredDisplayModeId = bestMode.modeId
            window.attributes = lp
        }
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (viewModel.inputHub.handleKeyEvent(event)) {
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    override fun dispatchGenericMotionEvent(event: MotionEvent): Boolean {
        if (viewModel.inputHub.handleGenericMotionEvent(event)) {
            return true
        }
        return super.dispatchGenericMotionEvent(event)
    }
}
