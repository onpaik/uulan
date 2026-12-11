#pragma once

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <vector>

#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avcodec_videodecoder.h>
#include <native_window/external_window.h>

class VideoDecoder {
public:
    using KeyframeCallback = std::function<void(bool throttled)>;

    ~VideoDecoder();
    void setKeyframeCallback(KeyframeCallback cb);
    void setOutputWindow(OHNativeWindow *window);
    void start(bool hevc, int width, int height, int fps);
    void stop();
    void enqueueFrame(const uint8_t *data, size_t len, uint32_t frameId, bool isKey);

    int streamWidth() const { return streamW_.load(std::memory_order_relaxed); }
    int streamHeight() const { return streamH_.load(std::memory_order_relaxed); }
    uint64_t decodedFrames() const { return decodedFrames_.load(std::memory_order_relaxed); }
    double decodeMs() const { return decodeMs_.load(std::memory_order_relaxed); }

    static std::string queryCodecCapabilitiesJson();

private:
    using Clock = std::chrono::steady_clock;

    struct Frame {
        std::vector<uint8_t> data;
        uint32_t id;
        bool key;
    };

    struct InputSlot {
        uint64_t gen;
        uint32_t index;
        OH_AVBuffer *buffer;
    };

    struct CallbackCtx {
        VideoDecoder &decoder;
        uint64_t gen;
    };

    void feedLoop(bool hevc, int width, int height, int fps);
    bool createCodec(const char *mime, OHNativeWindow *window, int width, int height, int fps);
    bool tryCreateCodec(const char *mime, const char *name, OHNativeWindow *window, int width, int height, int fps, bool lowLatency);
    void destroyCodec();
    void requestKeyframe(bool throttled);
    void fail(uint64_t gen);

    static void onCodecError(OH_AVCodec *codec, int32_t errorCode, void *userData);
    static void onStreamChanged(OH_AVCodec *codec, OH_AVFormat *format, void *userData);
    static void onNeedInputBuffer(OH_AVCodec *codec, uint32_t index, OH_AVBuffer *buffer, void *userData);
    static void onNewOutputBuffer(OH_AVCodec *codec, uint32_t index, OH_AVBuffer *buffer, void *userData);

    std::mutex mutex_;
    std::condition_variable cv_;
    OHNativeWindow *window_ = nullptr;
    bool running_ = false;
    bool waitingForKeyframe_ = true;
    bool queueReset_ = false;
    bool fault_ = false;
    bool lowLatencyDisabled_ = false;
    bool codecLowLatency_ = false;
    uint64_t nextCodecGen_ = 0;
    uint64_t activeCodecGen_ = 0;
    size_t renderingOutputs_ = 0;
    std::optional<std::pair<int, int>> outputSize_;
    std::deque<Frame> frames_;
    std::deque<InputSlot> inputs_;
    std::map<int64_t, Clock::time_point> submittedAt_;

    OH_AVCodec *codec_ = nullptr;
    std::unique_ptr<CallbackCtx> codecCtx_;
    std::thread feederThread_;

    std::atomic<int> streamW_{0};
    std::atomic<int> streamH_{0};
    std::atomic<uint64_t> decodedFrames_{0};
    std::atomic<double> decodeMs_{0};

    std::mutex cbMutex_;
    KeyframeCallback keyframeCb_;
};
