// Plays 16-bit mono sound on one output, chosen by its Android device id.
//
// Needed on the Fire Max 11: with Bluetooth headphones connected, its Android
// gives apps an empty list of sound devices, so Kotlin cannot pick the speaker.
#include <aaudio/AAudio.h>
#include <jni.h>
#include <time.h>
#include <unistd.h>

#include <vector>

static AAudioStream *stream(jlong handle) { return reinterpret_cast<AAudioStream *>(handle); }

extern "C" {

// 0 when the sound would not go to exactly this device.
JNIEXPORT jlong JNICALL
Java_com_example_khmer_1translator_SpeakerOut_open(JNIEnv *, jobject, jint deviceId, jint rate) {
    AAudioStreamBuilder *builder = nullptr;
    if (AAudio_createStreamBuilder(&builder) != AAUDIO_OK) return 0;
    AAudioStreamBuilder_setDeviceId(builder, deviceId);
    AAudioStreamBuilder_setFormat(builder, AAUDIO_FORMAT_PCM_I16);
    AAudioStreamBuilder_setChannelCount(builder, 1);
    AAudioStreamBuilder_setSampleRate(builder, rate);
    AAudioStream *s = nullptr;
    const aaudio_result_t opened = AAudioStreamBuilder_openStream(builder, &s);
    AAudioStreamBuilder_delete(builder);
    if (opened != AAUDIO_OK) return 0;
    if (AAudioStream_getDeviceId(s) != deviceId || AAudioStream_getSampleRate(s) != rate ||
        AAudioStream_getFormat(s) != AAUDIO_FORMAT_PCM_I16 ||
        AAudioStream_getChannelCount(s) != 1 || AAudioStream_requestStart(s) != AAUDIO_OK) {
        AAudioStream_close(s);
        return 0;
    }
    return reinterpret_cast<jlong>(s);
}

// False when it failed or the sound moved to another device.
JNIEXPORT jboolean JNICALL
Java_com_example_khmer_1translator_SpeakerOut_write(JNIEnv *env, jobject, jlong handle, jint deviceId,
                                                    jbyteArray pcm, jint offset, jint bytes) {
    std::vector<int16_t> samples(bytes / 2);
    env->GetByteArrayRegion(pcm, offset, static_cast<jsize>(samples.size() * 2),
                            reinterpret_cast<jbyte *>(samples.data()));
    if (env->ExceptionCheck()) return JNI_FALSE;
    size_t at = 0;
    while (at < samples.size()) {
        if (AAudioStream_getDeviceId(stream(handle)) != deviceId) return JNI_FALSE;
        const aaudio_result_t n = AAudioStream_write(
                stream(handle), samples.data() + at, static_cast<int32_t>(samples.size() - at), 1000000000LL);
        if (n <= 0) return JNI_FALSE;
        at += n;
    }
    return JNI_TRUE;
}

// How many samples are written but not heard yet.
JNIEXPORT jlong JNICALL
Java_com_example_khmer_1translator_SpeakerOut_waiting(JNIEnv *, jobject, jlong handle) {
    int64_t frame = 0, time = 0;
    const int64_t written = AAudioStream_getFramesWritten(stream(handle));
    if (AAudioStream_getTimestamp(stream(handle), CLOCK_MONOTONIC, &frame, &time) != AAUDIO_OK) {
        return written - AAudioStream_getFramesRead(stream(handle));
    }
    timespec now{};
    clock_gettime(CLOCK_MONOTONIC, &now);
    const int64_t since = now.tv_sec * 1000000000LL + now.tv_nsec - time;
    return written - (frame + since * AAudioStream_getSampleRate(stream(handle)) / 1000000000LL);
}

// Stops at once.
JNIEXPORT void JNICALL
Java_com_example_khmer_1translator_SpeakerOut_close(JNIEnv *, jobject, jlong handle) {
    AAudioStream_requestPause(stream(handle));
    AAudioStream_requestFlush(stream(handle));
    AAudioStream_close(stream(handle));
}
}
