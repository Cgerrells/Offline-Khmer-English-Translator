package com.example.khmer_translator

import android.util.Log

/** Sound on one output picked by its device id (src/main/cpp/speaker_out.cpp). */
object SpeakerOut {
    /** False on Android 7, which has no AAudio. */
    val available: Boolean = try {
        System.loadLibrary("speaker_out")
        true
    } catch (e: UnsatisfiedLinkError) {
        Log.w("SpeakerOut", "not available", e)
        false
    }

    /** A handle, or 0 when the sound would go anywhere else than [deviceId]. */
    external fun open(deviceId: Int, rate: Int): Long

    /** False when it failed or the sound moved to another output. */
    external fun write(handle: Long, deviceId: Int, pcm: ByteArray, offset: Int, bytes: Int): Boolean

    /** Samples written but not heard yet. */
    external fun waiting(handle: Long): Long

    /** Stops at once. [handle] cannot be used afterwards. */
    external fun close(handle: Long)
}
