#pragma once

#include <atomic>
#include <cstdint>
#include <mutex>

#include <ohaudio/native_audiorenderer.h>
#include <ohaudio/native_audiostreambuilder.h>

#include "uulan_mobile.h"

// 基于 OHAudio 的低延迟 48kHz 立体声 PCM 播放器。
class AudioPlayer {
public:
    AudioPlayer();
    ~AudioPlayer();

    bool start(const UulanNet *net, uint32_t sampleRate, uint16_t channels);
    void stop();

private:
    static OH_AudioData_Callback_Result onWriteData(
        OH_AudioRenderer *renderer,
        void *userData,
        void *audioData,
        int32_t audioDataSize);

    std::mutex mutex_;
    OH_AudioRenderer *renderer_ = nullptr;
    std::atomic<const UulanNet *> net_{nullptr};
    std::atomic<bool> playing_{false};
};
