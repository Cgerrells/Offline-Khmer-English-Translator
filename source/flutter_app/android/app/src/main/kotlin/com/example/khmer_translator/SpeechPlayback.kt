package com.example.khmer_translator

import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.os.Handler
import android.util.Log
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/**
 * Plays one sound that arrives in slices (16-bit little-endian mono) on its own thread.
 * [device] forces an output, null follows the system (earbuds when connected).
 * With [onlySpeaker] it is heard on the built-in speaker [speakerId] or not at all.
 * Call everything on the main thread.
 */
class SpeechPlayback(
    val id: Int,
    private val sampleRate: Int,
    private val device: AudioDeviceInfo?,
    private val onlySpeaker: Boolean,
    private val speakerId: Int?,
    private val mainHandler: Handler
) {
    private val slices = LinkedBlockingQueue<ByteArray>()
    private var onEnd: ((Boolean) -> Unit)? = null
    private var ended: Boolean? = null

    @Volatile
    private var stopped = false

    fun start() {
        thread(name = "speech-playback") {
            val heard = try {
                if (onlySpeaker) playOnSpeaker() else play()
            } catch (e: Exception) {
                Log.w("SpeechPlayback", "could not play", e)
                false
            }
            mainHandler.post { end(heard) }
        }
    }

    fun write(pcm: ByteArray) {
        if (pcm.isNotEmpty()) slices.add(pcm)
    }

    /** No more slices will come. [callback] runs once: true when all of it was heard. */
    fun finish(callback: (Boolean) -> Unit) {
        onEnd = callback
        slices.add(END)
        ended?.let { end(it) }
    }

    /** Silences it within a few hundredths of a second. */
    fun stop() {
        stopped = true
        slices.add(END) // wakes the thread when it waits for a slice
        end(false)
    }

    private fun end(heard: Boolean) {
        val result = ended ?: heard
        ended = result
        onEnd?.invoke(result)
        onEnd = null
    }

    private fun play(): Boolean {
        // Small, so that stopping doesn't have to wait for a long write.
        val bufferBytes = maxOf(
            sampleRate / 4 * 2, // a quarter of a second; must be whole 2-byte samples
            AudioTrack.getMinBufferSize(
                sampleRate, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT
            )
        )
        val track = AudioTrack(
            AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                .build(),
            AudioFormat.Builder()
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(sampleRate)
                .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                .build(),
            bufferBytes,
            AudioTrack.MODE_STREAM,
            AudioManager.AUDIO_SESSION_ID_GENERATE
        )
        try {
            if (device != null) track.setPreferredDevice(device)
            track.play()
            var frames = 0
            while (!stopped) {
                val slice = slices.take()
                if (slice === END) break
                if (!writeAll(track, slice)) return false
                frames += slice.size / 2
            }
            // The track only starts once its buffer is full: fill it up with silence.
            if (stopped || !writeAll(track, ByteArray(bufferBytes))) return false
            val deadline = System.currentTimeMillis() + bufferBytes * 1000L / (2 * sampleRate) + 2000
            while (!stopped && track.playbackHeadPosition < frames) {
                if (System.currentTimeMillis() > deadline) break
                Thread.sleep(20)
            }
            return !stopped
        } finally {
            try {
                track.pause()
                track.flush() // or it would still play what is buffered
            } catch (_: Exception) {
            }
            track.release()
        }
    }

    private fun playOnSpeaker(): Boolean {
        val id = speakerId
        val handle = if (id == null || !SpeakerOut.available) 0L else SpeakerOut.open(id, sampleRate)
        if (id == null || handle == 0L) {
            Log.w("SpeechPlayback", "kept silent: cannot reach the speaker")
            return false
        }
        try {
            val step = sampleRate / 10 and 1.inv() // 50 ms
            while (!stopped) {
                val slice = slices.take()
                if (slice === END) break
                var at = 0
                while (at < slice.size) {
                    val bytes = minOf(step, slice.size - at)
                    if (stopped || !SpeakerOut.write(handle, id, slice, at, bytes)) return false
                    at += bytes
                }
            }
            val deadline = System.currentTimeMillis() + 2000
            while (!stopped && SpeakerOut.waiting(handle) > 0) {
                if (System.currentTimeMillis() > deadline) break
                Thread.sleep(20)
            }
            return !stopped
        } finally {
            SpeakerOut.close(handle)
        }
    }

    /** False when it was stopped or the track failed. */
    private fun writeAll(track: AudioTrack, pcm: ByteArray): Boolean {
        val step = sampleRate / 10 and 1.inv() // 50 ms
        var at = 0
        while (at < pcm.size) {
            if (stopped) return false
            val written = track.write(pcm, at, minOf(step, pcm.size - at))
            if (written <= 0) return false
            at += written
        }
        return true
    }

    private companion object {
        val END = ByteArray(0)
    }
}
