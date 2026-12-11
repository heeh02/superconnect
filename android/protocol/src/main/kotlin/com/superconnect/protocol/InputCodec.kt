package com.superconnect.protocol

/**
 * Input event value adapter for the canonical Rust codec. The fixed 44-byte record crosses JNI;
 * Android captures MotionEvent/KeyEvent → InputEvent → FrameCodec(INPUT) → Mac.
 *
 * Layout (LE): type:u8 tool:u8 buttons:u8 flags:u8 | timestampMs:u64 | x:f32 y:f32 pressure:f32 |
 *              tiltX:f32 tiltY:f32 | scrollX:f32 scrollY:f32 | keyCode:u16 pointerId:u16
 */

enum class InputType(val value: Int) {
    TOUCH_DOWN(0), TOUCH_MOVE(1), TOUCH_UP(2), HOVER(3), KEY_DOWN(4), KEY_UP(5), SCROLL(6), ZOOM(7)
}

enum class InputTool(val value: Int) { FINGER(0), PEN(1), ERASER(2), MOUSE(3) }

object InputButtons { const val PRIMARY = 0x01; const val SECONDARY = 0x02 }

/** Keyboard modifiers carried in the `flags` byte for key events. The tablet reports which physical
 *  modifiers are held; the Mac maps their MEANING (e.g. tablet Ctrl → macOS Cmd). */
object InputFlags { const val SHIFT = 0x01; const val CONTROL = 0x02; const val ALT = 0x04; const val META = 0x08 }

data class InputEvent(
    val type: Int,
    val tool: Int = InputTool.FINGER.value,
    val buttons: Int = 0,
    val flags: Int = 0,
    val timestampMs: Long = 0,
    val x: Float = 0f,
    val y: Float = 0f,
    val pressure: Float = 0f,
    val tiltX: Float = 0f,
    val tiltY: Float = 0f,
    val scrollX: Float = 0f,
    val scrollY: Float = 0f,
    val keyCode: Int = 0,
    val pointerId: Int = 0,
)

object InputCodec {
    const val RECORD_SIZE = 44

    fun encode(e: InputEvent): ByteArray = WireNative.nativeEncodeInput(
        e.type, e.tool, e.buttons, e.flags, e.timestampMs,
        e.x, e.y, e.pressure, e.tiltX, e.tiltY, e.scrollX, e.scrollY, e.keyCode, e.pointerId,
    )

    fun decode(data: ByteArray): InputEvent? {
        if (data.size != RECORD_SIZE) return null
        val values = try {
            WireNative.withDirect(data) { direct ->
                WireNative.nativeDecodeInput(direct, 0, data.size)
            }
        } catch (_: IllegalArgumentException) {
            return null
        }
        check(values.size == 14) { "invalid native input result" }
        return InputEvent(
            type = values[0].toInt(), tool = values[1].toInt(), buttons = values[2].toInt(),
            flags = values[3].toInt(), timestampMs = values[4],
            x = Float.fromBits(values[5].toInt()), y = Float.fromBits(values[6].toInt()),
            pressure = Float.fromBits(values[7].toInt()), tiltX = Float.fromBits(values[8].toInt()),
            tiltY = Float.fromBits(values[9].toInt()), scrollX = Float.fromBits(values[10].toInt()),
            scrollY = Float.fromBits(values[11].toInt()), keyCode = values[12].toInt(),
            pointerId = values[13].toInt(),
        )
    }
}
