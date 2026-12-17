package com.spencershulem.prismplay.streaming

import android.content.Context
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import com.spencershulem.prismplay.core.GamepadInputState
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

object GamepadButtonBits {
    const val DPAD_UP = 0x0001
    const val DPAD_DOWN = 0x0002
    const val DPAD_LEFT = 0x0004
    const val DPAD_RIGHT = 0x0008
    const val START = 0x0010
    const val BACK = 0x0020
    const val LEFT_THUMB = 0x0040
    const val RIGHT_THUMB = 0x0080
    const val LEFT_SHOULDER = 0x0100
    const val RIGHT_SHOULDER = 0x0200
    const val A = 0x1000
    const val B = 0x2000
    const val X = 0x4000
    const val Y = 0x8000
}

class GamepadInputHub(private val context: Context) {
    private val _state = MutableStateFlow(GamepadInputState())
    val state: StateFlow<GamepadInputState> = _state.asStateFlow()

    private val _controllerName = MutableStateFlow("No Hardware Controller")
    val controllerName: StateFlow<String> = _controllerName.asStateFlow()

    fun refreshConnectedName() {
        val pad = InputDevice.getDeviceIds()
            .toList()
            .mapNotNull { InputDevice.getDevice(it) }
            .firstOrNull { dev ->
                val src = dev.sources
                (src and InputDevice.SOURCE_GAMEPAD == InputDevice.SOURCE_GAMEPAD) ||
                    (src and InputDevice.SOURCE_JOYSTICK == InputDevice.SOURCE_JOYSTICK)
            }
        _controllerName.value = pad?.name ?: "No Hardware Controller"
    }

    fun handleKeyEvent(event: KeyEvent): Boolean {
        val bit = when (event.keyCode) {
            KeyEvent.KEYCODE_BUTTON_A -> GamepadButtonBits.A
            KeyEvent.KEYCODE_BUTTON_B -> GamepadButtonBits.B
            KeyEvent.KEYCODE_BUTTON_X -> GamepadButtonBits.X
            KeyEvent.KEYCODE_BUTTON_Y -> GamepadButtonBits.Y
            KeyEvent.KEYCODE_BUTTON_L1 -> GamepadButtonBits.LEFT_SHOULDER
            KeyEvent.KEYCODE_BUTTON_R1 -> GamepadButtonBits.RIGHT_SHOULDER
            KeyEvent.KEYCODE_BUTTON_START -> GamepadButtonBits.START
            KeyEvent.KEYCODE_BUTTON_SELECT -> GamepadButtonBits.BACK
            KeyEvent.KEYCODE_BUTTON_THUMBL -> GamepadButtonBits.LEFT_THUMB
            KeyEvent.KEYCODE_BUTTON_THUMBR -> GamepadButtonBits.RIGHT_THUMB
            KeyEvent.KEYCODE_DPAD_UP -> GamepadButtonBits.DPAD_UP
            KeyEvent.KEYCODE_DPAD_DOWN -> GamepadButtonBits.DPAD_DOWN
            KeyEvent.KEYCODE_DPAD_LEFT -> GamepadButtonBits.DPAD_LEFT
            KeyEvent.KEYCODE_DPAD_RIGHT -> GamepadButtonBits.DPAD_RIGHT
            else -> return false
        }
        val cur = _state.value
        val nextButtons = if (event.action == KeyEvent.ACTION_DOWN) {
            cur.buttons or bit
        } else {
            cur.buttons and bit.inv()
        }
        _state.value = cur.copy(buttons = nextButtons)
        event.device?.name?.let { _controllerName.value = it }
        return true
    }

    fun setVirtualButton(maskBit: Int, pressed: Boolean) {
        val cur = _state.value
        val nextButtons = if (pressed) {
            cur.buttons or maskBit
        } else {
            cur.buttons and maskBit.inv()
        }
        if (nextButtons != cur.buttons) {
            _state.value = cur.copy(buttons = nextButtons)
        }
    }

    fun handleGenericMotionEvent(event: MotionEvent): Boolean {
        if ((event.source and InputDevice.SOURCE_JOYSTICK) == 0 &&
            (event.source and InputDevice.SOURCE_GAMEPAD) == 0
        ) {
            return false
        }
        fun deadzone(v: Float): Float = if (kotlin.math.abs(v) < 0.08f) 0f else v.coerceIn(-1f, 1f)
        val hatX = event.getAxisValue(MotionEvent.AXIS_HAT_X)
        val hatY = event.getAxisValue(MotionEvent.AXIS_HAT_Y)
        var buttons = _state.value.buttons and
            (GamepadButtonBits.DPAD_LEFT or GamepadButtonBits.DPAD_RIGHT or
                GamepadButtonBits.DPAD_UP or GamepadButtonBits.DPAD_DOWN).inv()
        if (hatX < -0.5f) buttons = buttons or GamepadButtonBits.DPAD_LEFT
        if (hatX > 0.5f) buttons = buttons or GamepadButtonBits.DPAD_RIGHT
        if (hatY < -0.5f) buttons = buttons or GamepadButtonBits.DPAD_UP
        if (hatY > 0.5f) buttons = buttons or GamepadButtonBits.DPAD_DOWN

        _state.value = _state.value.copy(
            buttons = buttons,
            leftStickX = deadzone(event.getAxisValue(MotionEvent.AXIS_X)),
            leftStickY = deadzone(event.getAxisValue(MotionEvent.AXIS_Y)),
            rightStickX = deadzone(event.getAxisValue(MotionEvent.AXIS_Z)),
            rightStickY = deadzone(event.getAxisValue(MotionEvent.AXIS_RZ)),
            leftTrigger = event.getAxisValue(MotionEvent.AXIS_LTRIGGER).coerceIn(0f, 1f),
            rightTrigger = event.getAxisValue(MotionEvent.AXIS_RTRIGGER).coerceIn(0f, 1f)
        )
        event.device?.name?.let { _controllerName.value = it }
        return true
    }

    fun pulseRumble(durationMs: Long = 90) {
        val vibrator: Vibrator? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val vm = context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager
            vm?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
        }
        vibrator?.vibrate(VibrationEffect.createOneShot(durationMs, VibrationEffect.DEFAULT_AMPLITUDE))
    }
}
