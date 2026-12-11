#include "audio_player.h"

#include <cstring>
#include <hilog/log.h>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x3200
#define LOG_TAG "UulanAudio"

AudioPlayer::AudioPlayer() = default;

AudioPlayer::~AudioPlayer() {
    stop();
}

bool AudioPlayer::start(const UulanNet *net, uint32_t sampleRate, uint16_t channels) {
    stop();
    if (!net) {
        return false;
    }

    std::lock_guard<std::mutex> lock(mutex_);
    uint32_t rate = sampleRate > 0 ? sampleRate : 48000;
    uint16_t ch = channels > 0 ? channels : 2;

    OH_AudioStreamBuilder *builder = nullptr;
    OH_AudioStream_Result res = OH_AudioStreamBuilder_Create(&builder, AUDIOSTREAM_TYPE_RENDERER);
    if (res != AUDIOSTREAM_SUCCESS || !builder) {
        OH_LOG_ERROR(LOG_APP, "OH_AudioStreamBuilder_Create failed: %{public}d", res);
        return false;
    }

    OH_AudioStreamBuilder_SetSamplingRate(builder, static_cast<int32_t>(rate));
    OH_AudioStreamBuilder_SetChannelCount(builder, static_cast<int32_t>(ch));
    OH_AudioStreamBuilder_SetSampleFormat(builder, AUDIOSTREAM_SAMPLE_S16LE);
    OH_AudioStreamBuilder_SetLatencyMode(builder, AUDIOSTREAM_LATENCY_MODE_FAST);
    OH_AudioStreamBuilder_SetRendererInfo(builder, AUDIOSTREAM_USAGE_GAME);
    OH_AudioStreamBuilder_SetRendererWriteDataCallback(builder, &AudioPlayer::onWriteData, this);

    net_.store(net, std::memory_order_release);
    playing_.store(true, std::memory_order_release);

    OH_AudioRenderer *renderer = nullptr;
    res = OH_AudioStreamBuilder_GenerateRenderer(builder, &renderer);
    OH_AudioStreamBuilder_Destroy(builder);
    if (res != AUDIOSTREAM_SUCCESS || !renderer) {
        OH_LOG_ERROR(LOG_APP, "GenerateRenderer failed: %{public}d", res);
        playing_.store(false, std::memory_order_release);
        net_.store(nullptr, std::memory_order_release);
        return false;
    }

    res = OH_AudioRenderer_Start(renderer);
    if (res != AUDIOSTREAM_SUCCESS) {
        OH_LOG_ERROR(LOG_APP, "OH_AudioRenderer_Start failed: %{public}d", res);
        OH_AudioRenderer_Release(renderer);
        playing_.store(false, std::memory_order_release);
        net_.store(nullptr, std::memory_order_release);
        return false;
    }

    renderer_ = renderer;
    OH_LOG_INFO(LOG_APP, "OHAudio started: %{public}u Hz, %{public}u ch", rate, ch);
    return true;
}

void AudioPlayer::stop() {
    std::lock_guard<std::mutex> lock(mutex_);
    playing_.store(false, std::memory_order_release);
    if (renderer_) {
        OH_AudioRenderer_Stop(renderer_);
        OH_AudioRenderer_Release(renderer_);
        renderer_ = nullptr;
    }
    net_.store(nullptr, std::memory_order_release);
}

OH_AudioData_Callback_Result AudioPlayer::onWriteData(
    OH_AudioRenderer * /*renderer*/,
    void *userData,
    void *audioData,
    int32_t audioDataSize) {
    if (!audioData || audioDataSize <= 0) {
        return AUDIO_DATA_CALLBACK_RESULT_INVALID;
    }
    auto *self = static_cast<AudioPlayer *>(userData);
    if (!self || !self->playing_.load(std::memory_order_acquire)) {
        std::memset(audioData, 0, static_cast<size_t>(audioDataSize));
        return AUDIO_DATA_CALLBACK_RESULT_VALID;
    }
    const UulanNet *net = self->net_.load(std::memory_order_acquire);
    if (!net) {
        std::memset(audioData, 0, static_cast<size_t>(audioDataSize));
        return AUDIO_DATA_CALLBACK_RESULT_VALID;
    }

    size_t wantSamples = static_cast<size_t>(audioDataSize) / sizeof(int16_t);
    auto *pcm = static_cast<int16_t *>(audioData);
    size_t got = uulan_net_audio_pop(net, pcm, wantSamples, 30);
    if (got < wantSamples) {
        std::memset(pcm + got, 0, (wantSamples - got) * sizeof(int16_t));
    }
    return AUDIO_DATA_CALLBACK_RESULT_VALID;
}
