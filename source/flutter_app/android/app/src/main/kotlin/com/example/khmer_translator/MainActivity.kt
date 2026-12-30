package com.example.khmer_translator

import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.media.MediaRouter
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/**
 * Exposes the current audio OUTPUT route to Dart (lib/audio/output_route.dart):
 *  - MethodChannel  'khmer_translator/audio_route'         method 'current' -> {kind, name}
 *                                                          method 'openAppSettings' -> Bool (app module)
 *  - EventChannel   'khmer_translator/audio_route_events'  emits {kind, name} on listen and on change
 * kind is "headphones" or "speaker". minSdk is 24, AudioDeviceCallback needs 23: no guards needed
 * for the APIs used; newer device-type constants are compile-time ints (safe on old devices).
 *
 * Plays offline speech PCM (lib/tts/offline_speech_engine.dart):
 *  - MethodChannel  'khmer_translator/speech'
 *      'start'  {sampleRate: Int, speaker: Bool, offHeadphones: Bool} -> Int id; stops an
 *               older sound. With offHeadphones and headphones connected it is heard on the
 *               built-in speaker or not at all.
 *      'write'  {id, pcm: ByteArray (16-bit LE mono)}: queues the next slice
 *      'finish' {id} -> Bool: answers true once all of it has been heard, false when it
 *               was stopped or failed
 *      'stop'   stops the current sound at once
 */
class MainActivity : FlutterActivity() {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var deviceCallback: AudioDeviceCallback? = null
    private var eventSink: EventChannel.EventSink? = null
    private var lastSent: Map<String, String>? = null

    private var speech: SpeechPlayback? = null
    private var nextSpeechId = 0

    private val languageFiles = LanguageFiles(this, mainHandler)

    private val audioManager: AudioManager
        get() = applicationContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager

    private val mediaRouter: MediaRouter
        get() = applicationContext.getSystemService(Context.MEDIA_ROUTER_SERVICE) as MediaRouter

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        MethodChannel(messenger, "khmer_translator/audio_route").setMethodCallHandler { call, result ->
            when (call.method) {
                "current" -> try {
                    result.success(currentRoute())
                } catch (e: Exception) {
                    result.error("route_error", e.message, null)
                }
                "openAppSettings" -> try {
                    // App info page: Permissions › Microphone (used by the mic-denied banner).
                    val intent = Intent(
                        Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                        Uri.fromParts("package", packageName, null)
                    ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    startActivity(intent)
                    result.success(true)
                } catch (e: Exception) {
                    result.success(false)
                }
                else -> result.notImplemented()
            }
        }

        // How hot the device is: 0 none .. 6 shutdown, null before Android 10.
        MethodChannel(messenger, "khmer_translator/heat").setMethodCallHandler { call, result ->
            if (call.method != "status") {
                result.notImplemented()
            } else if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                result.success(null)
            } else {
                val power = getSystemService(Context.POWER_SERVICE) as PowerManager
                result.success(power.currentThermalStatus)
            }
        }

        EventChannel(messenger, "khmer_translator/audio_route_events").setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                    lastSent = null
                    registerCallback()
                    sendRouteIfChanged()
                }

                override fun onCancel(arguments: Any?) {
                    unregisterCallback()
                    eventSink = null
                    lastSent = null
                }
            }
        )

        MethodChannel(messenger, "khmer_translator/speech").setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    speech?.stop()
                    val started = SpeechPlayback(
                        id = ++nextSpeechId,
                        sampleRate = call.argument<Int>("sampleRate")!!,
                        device = if (call.argument<Boolean>("speaker") == true) builtInSpeaker() else null,
                        onlySpeaker = call.argument<Boolean>("offHeadphones") == true && headphonesConnected(),
                        speakerId = speakerId(),
                        mainHandler = mainHandler
                    )
                    speech = started
                    started.start()
                    result.success(started.id)
                }
                "write" -> {
                    speech?.takeIf { it.id == call.argument<Int>("id") }?.write(call.argument<ByteArray>("pcm")!!)
                    result.success(null)
                }
                "finish" -> {
                    val current = speech?.takeIf { it.id == call.argument<Int>("id") }
                    if (current == null) result.success(false) else current.finish { result.success(it) }
                }
                "stop" -> {
                    speech?.stop()
                    speech = null
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        // Language files: pick a downloaded zip and unpack it into the models folder.
        MethodChannel(messenger, "khmer_translator/language_files").setMethodCallHandler { call, result ->
            languageFiles.handle(call, result)
        }
        EventChannel(messenger, "khmer_translator/language_files_events").setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) =
                    languageFiles.onListen(events)

                override fun onCancel(arguments: Any?) = languageFiles.onCancel()
            }
        )
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (!languageFiles.onActivityResult(requestCode, resultCode, data)) {
            super.onActivityResult(requestCode, resultCode, data)
        }
    }

    override fun onDestroy() {
        speech?.stop()
        speech = null
        unregisterCallback()
        eventSink = null
        super.onDestroy()
    }

    private fun builtInSpeaker(): AudioDeviceInfo? = audioManager
        .getDevices(AudioManager.GET_DEVICES_OUTPUTS)
        .firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }

    private fun headphonesConnected(): Boolean = try {
        currentRoute()["kind"] == "headphones"
    } catch (_: Exception) {
        true // don't know: rather silent than Khmer in someone's ears
    }

    /** The built-in speaker's device id, remembered for when Android won't list the devices. */
    private fun speakerId(): Int? {
        val prefs = getPreferences(Context.MODE_PRIVATE)
        val id = builtInSpeaker()?.id ?: return prefs.getInt("speakerId", -1).takeIf { it >= 0 }
        if (id != prefs.getInt("speakerId", -1)) prefs.edit().putInt("speakerId", id).apply()
        return id
    }

    /**
     * Headphones as the media router sees them. The Fire Max 11's Android fails to list any
     * sound device (an empty list) while Bluetooth headphones are connected.
     */
    @Suppress("DEPRECATION")
    private fun routeWithoutDeviceList(): Map<String, String> {
        val route = mediaRouter.getSelectedRoute(MediaRouter.ROUTE_TYPE_LIVE_AUDIO)
        if (route?.deviceType == MediaRouter.RouteInfo.DEVICE_TYPE_BLUETOOTH || audioManager.isBluetoothA2dpOn) {
            val name = route?.takeIf { it.deviceType == MediaRouter.RouteInfo.DEVICE_TYPE_BLUETOOTH }?.name
            return mapOf("kind" to "headphones", "name" to (name?.toString()?.trim().orEmpty().ifEmpty { "Bluetooth headphones" }))
        }
        if (audioManager.isWiredHeadsetOn) return mapOf("kind" to "headphones", "name" to "Wired headphones")
        return mapOf("kind" to "speaker", "name" to "Phone speaker")
    }

    private val routerCallback = object : MediaRouter.SimpleCallback() {
        override fun onRouteSelected(router: MediaRouter, type: Int, info: MediaRouter.RouteInfo) = sendRouteIfChanged()
        override fun onRouteChanged(router: MediaRouter, info: MediaRouter.RouteInfo) = sendRouteIfChanged()
    }

    private fun registerCallback() {
        if (deviceCallback != null) return
        val cb = object : AudioDeviceCallback() {
            override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>?) {
                sendRouteIfChanged()
            }

            override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>?) {
                sendRouteIfChanged()
            }
        }
        deviceCallback = cb
        mediaRouter.addCallback(MediaRouter.ROUTE_TYPE_LIVE_AUDIO, routerCallback)
        // Note: registering immediately calls onAudioDevicesAdded with the current devices.
        audioManager.registerAudioDeviceCallback(cb, mainHandler)
    }

    private fun unregisterCallback() {
        mediaRouter.removeCallback(routerCallback)
        deviceCallback?.let {
            try {
                audioManager.unregisterAudioDeviceCallback(it)
            } catch (_: Exception) {
            }
        }
        deviceCallback = null
    }

    private fun sendRouteIfChanged() {
        val sink = eventSink ?: return
        val route = try {
            currentRoute()
        } catch (_: Exception) {
            return
        }
        if (route == lastSent) return
        lastSent = route
        sink.success(route)
    }

    /** Headphone-type output devices, by preference (Bluetooth first: it takes media audio). */
    @SuppressLint("InlinedApi")
    private fun headphonePriority(type: Int): Int = when (type) {
        AudioDeviceInfo.TYPE_BLUETOOTH_A2DP -> 0
        AudioDeviceInfo.TYPE_BLE_HEADSET -> 1          // API 31
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO -> 2
        AudioDeviceInfo.TYPE_USB_HEADSET -> 3          // API 26
        AudioDeviceInfo.TYPE_WIRED_HEADPHONES -> 4
        AudioDeviceInfo.TYPE_WIRED_HEADSET -> 4
        else -> -1
    }

    @SuppressLint("InlinedApi")
    private fun currentRoute(): Map<String, String> {
        val outputs = audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
        if (outputs.isEmpty()) return routeWithoutDeviceList()
        speakerId() // remember it while the list works
        val best = outputs
            .filter { headphonePriority(it.type) >= 0 }
            .minByOrNull { headphonePriority(it.type) }
            ?: return mapOf("kind" to "speaker", "name" to "Phone speaker")

        val product = best.productName?.toString()?.trim().orEmpty()
        val name = when (best.type) {
            AudioDeviceInfo.TYPE_WIRED_HEADPHONES, AudioDeviceInfo.TYPE_WIRED_HEADSET ->
                "Wired headphones"   // productName is usually the phone model here
            AudioDeviceInfo.TYPE_USB_HEADSET ->
                product.ifEmpty { "USB headset" }
            else -> product.ifEmpty { "Bluetooth headphones" }
        }
        return mapOf("kind" to "headphones", "name" to name)
    }
}
