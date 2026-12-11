#include "video_decoder.h"

#include <algorithm>
#include <cstring>
#include <sstream>
#include <utility>

#include <hilog/log.h>
#include <multimedia/player_framework/native_avcapability.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avformat.h>
#include <native_image/native_image.h>

#include "stream_shape.h"

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x3200
#define LOG_TAG "UulanVdec"

namespace {
constexpr size_t kMaxFrameQueue = 16;
constexpr size_t kDecodeSamples = 64;
constexpr int64_t kProbePts = 1000;
constexpr uint8_t kHevc444Sample[] = {
    0x00, 0x00, 0x00, 0x01, 0x40, 0x01, 0x0c, 0x01, 0xff, 0xff, 0x04, 0x08, 0x00, 0x00,
    0x03, 0x00, 0x9e, 0x28, 0x00, 0x00, 0x03, 0x00, 0x00, 0x1e, 0xba, 0x02, 0x40,
    0x00, 0x00, 0x00, 0x01, 0x42, 0x01, 0x01, 0x04, 0x08, 0x00, 0x00, 0x03, 0x00, 0x9e,
    0x28, 0x00, 0x00, 0x03, 0x00, 0x00, 0x1e, 0x90, 0x02, 0x04, 0x04, 0x0b, 0x2d, 0xd4,
    0x92, 0x65, 0x78, 0x0b, 0x40, 0x40, 0x00, 0x00, 0x03, 0x00, 0x40, 0x00, 0x00, 0x03,
    0x00, 0x42,
    0x00, 0x00, 0x00, 0x01, 0x44, 0x01, 0xc1, 0x72, 0x86, 0x0c, 0x02, 0x24,
    0x00, 0x00, 0x00, 0x01, 0x28, 0x01, 0xaf, 0x78, 0xeb, 0xae, 0xfb, 0xfe, 0x75, 0x57,
    0xca, 0xc1, 0x71, 0x43, 0x16, 0xf5, 0xc2, 0x40, 0x91, 0x80,
};

OH_AVCapability *hardwareCapability(const char *mime) {
    return OH_AVCodec_GetCapabilityByCategory(mime, false, HARDWARE);
}

struct CapabilitySummary {
    std::string name;
    bool lowLatency = false;
    std::string maxRealTime;
};

CapabilitySummary summarize(OH_AVCapability *cap) {
    if (!cap) return {{}, false, "仅软件解码"};
    CapabilitySummary summary;
    const char *name = OH_AVCapability_GetName(cap);
    if (name) summary.name = name;
    summary.lowLatency = OH_AVCapability_IsFeatureSupported(cap, VIDEO_LOW_LATENCY);
    constexpr std::pair<int, int> sizes[] = {
        {3840, 2160}, {3200, 1800}, {2560, 1440}, {1920, 1080}, {1280, 720},
    };
    for (const auto &[w, h] : sizes) {
        for (int fps : {120, 60}) {
            if (OH_AVCapability_AreVideoSizeAndFrameRateSupported(cap, w, h, fps)) {
                summary.maxRealTime = std::to_string(w) + "×" + std::to_string(h) + " @ " +
                                      std::to_string(fps) + " fps";
                return summary;
            }
        }
    }
    summary.maxRealTime = "720p60 以下";
    return summary;
}

void writeJsonString(std::ostream &out, const std::string &s) {
    out << '"';
    for (char c : s) {
        if (c == '"' || c == '\\') out << '\\';
        out << c;
    }
    out << '"';
}

OH_AVErrCode configureDecoder(OH_AVCodec *codec, int w, int h, int fps, bool lowLatency) {
    OH_AVFormat *format = OH_AVFormat_Create();
    if (!format) return AV_ERR_NO_MEMORY;
    OH_AVFormat_SetIntValue(format, OH_MD_KEY_WIDTH, w);
    OH_AVFormat_SetIntValue(format, OH_MD_KEY_HEIGHT, h);
    OH_AVFormat_SetDoubleValue(format, OH_MD_KEY_FRAME_RATE, static_cast<double>(fps));
    if (lowLatency) OH_AVFormat_SetIntValue(format, OH_MD_KEY_VIDEO_ENABLE_LOW_LATENCY, 1);
    OH_AVErrCode result = OH_VideoDecoder_Configure(codec, format);
    OH_AVFormat_Destroy(format);
    return result;
}

OH_AVErrCode pushInput(OH_AVCodec *codec, uint32_t index, OH_AVBuffer *buffer, const uint8_t *data,
                      size_t size, int64_t pts, uint32_t flags) {
    if (size != 0) {
        auto *dst = OH_AVBuffer_GetAddr(buffer);
        int32_t capacity = OH_AVBuffer_GetCapacity(buffer);
        if (!dst || capacity <= 0 || size > static_cast<size_t>(capacity)) return AV_ERR_NO_MEMORY;
        std::memcpy(dst, data, size);
    }
    OH_AVCodecBufferAttr attr{pts, static_cast<int32_t>(size), 0, flags};
    OH_AVErrCode result = OH_AVBuffer_SetBufferAttr(buffer, &attr);
    return result == AV_ERR_OK ? OH_VideoDecoder_PushInputBuffer(codec, index) : result;
}

struct Probe {
    struct Slot {
        uint32_t index;
        OH_AVBuffer *buffer;
    };

    std::mutex mutex;
    std::condition_variable cv;
    std::deque<Slot> inputs;
    std::deque<Slot> outputs;
    int32_t error = AV_ERR_OK;
    bool surfaceFrame = false;

    static void onInput(OH_AVCodec *, uint32_t index, OH_AVBuffer *buffer, void *context) {
        auto &probe = *static_cast<Probe *>(context);
        std::lock_guard<std::mutex> lock(probe.mutex);
        if (buffer) probe.inputs.push_back({index, buffer});
        probe.cv.notify_one();
    }

    static void onOutput(OH_AVCodec *, uint32_t index, OH_AVBuffer *buffer, void *context) {
        auto &probe = *static_cast<Probe *>(context);
        std::lock_guard<std::mutex> lock(probe.mutex);
        probe.outputs.push_back({index, buffer});
        probe.cv.notify_one();
    }

    static void onError(OH_AVCodec *, int32_t error, void *context) {
        auto &probe = *static_cast<Probe *>(context);
        std::lock_guard<std::mutex> lock(probe.mutex);
        probe.error = error;
        probe.cv.notify_one();
    }

    static void onFrame(void *context) {
        auto &probe = *static_cast<Probe *>(context);
        std::lock_guard<std::mutex> lock(probe.mutex);
        probe.surfaceFrame = true;
        probe.cv.notify_one();
    }

    static void onFormat(OH_AVCodec *, OH_AVFormat *, void *) {}
};

std::optional<bool> probeFailure(int32_t error) {
    if (error == AV_ERR_UNSUPPORT || error == AV_ERR_UNSUPPORTED_FORMAT || error == AV_ERR_INPUT_DATA_ERROR) {
        return false;
    }
    return std::nullopt;
}

std::optional<bool> probeHevc444(const std::string &name) {
    using Clock = std::chrono::steady_clock;
    const auto deadline = Clock::now() + std::chrono::milliseconds(300);
    Probe probe;
    OH_NativeImage *image = OH_ConsumerSurface_Create();
    if (!image) return std::nullopt;
    OH_OnFrameAvailableListener listener{&probe, &Probe::onFrame};
    bool listening = OH_NativeImage_SetOnFrameAvailableListener(image, listener) == 0;
    OHNativeWindow *window = listening ? OH_NativeImage_AcquireNativeWindow(image) : nullptr;
    OH_AVCodec *codec = window ? OH_VideoDecoder_CreateByName(name.c_str()) : nullptr;
    std::optional<bool> result;
    if (codec) {
        OH_AVCodecCallback callbacks{&Probe::onError, &Probe::onFormat, &Probe::onInput, &Probe::onOutput};
        auto err = OH_VideoDecoder_RegisterCallback(codec, callbacks, &probe);
        if (err == AV_ERR_OK) err = configureDecoder(codec, 128, 128, 60, false);
        if (err == AV_ERR_OK) err = OH_VideoDecoder_SetSurface(codec, window);
        if (err == AV_ERR_OK) err = OH_VideoDecoder_Prepare(codec);
        if (err == AV_ERR_OK) err = OH_VideoDecoder_Start(codec);
        if (err == AV_ERR_OK) {
            int sent = 0;
            bool rendered = false;
            bool eos = false;
            while (Clock::now() < deadline) {
                std::unique_lock<std::mutex> lock(probe.mutex);
                if (!probe.cv.wait_until(lock, deadline, [&] {
                    return probe.error != AV_ERR_OK || (sent < 2 && !probe.inputs.empty()) ||
                           !probe.outputs.empty() || (sent == 2 && eos && rendered && probe.surfaceFrame);
                })) break;
                if (sent == 2 && eos && rendered && probe.surfaceFrame && probe.outputs.empty()) {
                    result = true;
                    break;
                }
                if (probe.error != AV_ERR_OK) {
                    result = probeFailure(probe.error);
                    break;
                }
                if (sent < 2 && !probe.inputs.empty()) {
                    auto slot = probe.inputs.front();
                    probe.inputs.pop_front();
                    lock.unlock();
                    const bool sample = sent++ == 0;
                    err = pushInput(codec, slot.index, slot.buffer, sample ? kHevc444Sample : nullptr,
                                    sample ? sizeof(kHevc444Sample) : 0, sample ? kProbePts : kProbePts * 2,
                                    sample ? AVCODEC_BUFFER_FLAGS_SYNC_FRAME : AVCODEC_BUFFER_FLAGS_EOS);
                    if (err != AV_ERR_OK) {
                        result = probeFailure(err);
                        break;
                    }
                } else if (!probe.outputs.empty()) {
                    auto slot = probe.outputs.front();
                    probe.outputs.pop_front();
                    lock.unlock();
                    OH_AVCodecBufferAttr attr{};
                    bool hasAttr = slot.buffer && OH_AVBuffer_GetBufferAttr(slot.buffer, &attr) == AV_ERR_OK;
                    bool validFrame = hasAttr && !(attr.flags & AVCODEC_BUFFER_FLAGS_CODEC_DATA) &&
                        (attr.size > 0 || attr.pts == kProbePts);
                    if (validFrame) {
                        err = OH_VideoDecoder_RenderOutputBuffer(codec, slot.index);
                        rendered = rendered || err == AV_ERR_OK;
                        if (err != AV_ERR_OK) OH_VideoDecoder_FreeOutputBuffer(codec, slot.index);
                    } else {
                        OH_VideoDecoder_FreeOutputBuffer(codec, slot.index);
                    }
                    eos = eos || (hasAttr && (attr.flags & AVCODEC_BUFFER_FLAGS_EOS));
                    if (eos && !rendered && !validFrame) {
                        result = false;
                        break;
                    }
                }
            }
            {
                std::lock_guard<std::mutex> lock(probe.mutex);
                if (sent == 2 && rendered && probe.surfaceFrame) result = true;
            }
            OH_VideoDecoder_Stop(codec);
        } else {
            result = probeFailure(err);
        }
        OH_VideoDecoder_Destroy(codec);
    }
    if (listening) OH_NativeImage_UnsetOnFrameAvailableListener(image);
    OH_NativeImage_Destroy(&image);
    return result;
}

bool hardwareHevc444(const std::string &name) {
    if (name.empty()) return false;
    static std::mutex mutex;
    static std::optional<bool> cached;
    std::lock_guard<std::mutex> lock(mutex);
    if (!cached.has_value()) cached = probeHevc444(name);
    return cached.value_or(false);
}

const char *videoMime(bool hevc) {
    return hevc ? OH_AVCODEC_MIMETYPE_VIDEO_HEVC : OH_AVCODEC_MIMETYPE_VIDEO_AVC;
}

}

VideoDecoder::~VideoDecoder() {
    stop();
}

void VideoDecoder::setKeyframeCallback(KeyframeCallback cb) {
    std::lock_guard<std::mutex> lock(cbMutex_);
    keyframeCb_ = std::move(cb);
}

void VideoDecoder::requestKeyframe(bool throttled) {
    KeyframeCallback cb;
    {
        std::lock_guard<std::mutex> lock(cbMutex_);
        cb = keyframeCb_;
    }
    if (cb) cb(throttled);
}

void VideoDecoder::setOutputWindow(OHNativeWindow *window) {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        window_ = window;
    }
    cv_.notify_all();
}

void VideoDecoder::start(bool hevc, int width, int height, int fps) {
    stop();
    width = width > 0 ? width : 1920;
    height = height > 0 ? height : 1080;
    fps = fps > 0 ? fps : 60;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        running_ = true;
        waitingForKeyframe_ = true;
        queueReset_ = false;
        fault_ = false;
        lowLatencyDisabled_ = false;
        codecLowLatency_ = false;
        streamW_.store(width, std::memory_order_relaxed);
        streamH_.store(height, std::memory_order_relaxed);
        decodedFrames_.store(0, std::memory_order_relaxed);
        decodeMs_.store(0, std::memory_order_relaxed);
    }
    feederThread_ = std::thread(&VideoDecoder::feedLoop, this, hevc, width, height, fps);
}

void VideoDecoder::stop() {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        running_ = false;
        frames_.clear();
    }
    cv_.notify_all();
    if (feederThread_.joinable()) feederThread_.join();
}

void VideoDecoder::enqueueFrame(const uint8_t *data, size_t len, uint32_t frameId, bool isKey) {
    if (!data || len == 0) return;
    bool overflow = false;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (!running_) return;
        if (frames_.size() >= kMaxFrameQueue) {
            frames_.clear();
            waitingForKeyframe_ = true;
            queueReset_ = overflow = true;
        }
        frames_.push_back({std::vector<uint8_t>(data, data + len), frameId, isKey});
    }
    cv_.notify_all();
    if (overflow) requestKeyframe(true);
}

bool VideoDecoder::tryCreateCodec(const char *mime, const char *name, OHNativeWindow *window,
                                  int width, int height, int fps, bool lowLatency) {
    codec_ = name && *name ? OH_VideoDecoder_CreateByName(name) : OH_VideoDecoder_CreateByMime(mime);
    if (!codec_) {
        OH_LOG_WARN(LOG_APP, "创建解码器失败：%{public}s (name=%{public}s)", mime, name ? name : "mime");
        return false;
    }
    {
        std::lock_guard<std::mutex> lock(mutex_);
        activeCodecGen_ = ++nextCodecGen_;
        codecLowLatency_ = lowLatency;
        codecCtx_ = std::make_unique<CallbackCtx>(CallbackCtx{*this, activeCodecGen_});
    }
    OH_AVCodecCallback callbacks{&VideoDecoder::onCodecError, &VideoDecoder::onStreamChanged,
                                 &VideoDecoder::onNeedInputBuffer, &VideoDecoder::onNewOutputBuffer};
    auto err = OH_VideoDecoder_RegisterCallback(codec_, callbacks, codecCtx_.get());
    if (err == AV_ERR_OK) err = configureDecoder(codec_, width, height, fps, lowLatency);
    if (err == AV_ERR_OK) err = OH_VideoDecoder_SetSurface(codec_, window);
    if (err == AV_ERR_OK) err = OH_VideoDecoder_Prepare(codec_);
    if (err == AV_ERR_OK) err = OH_VideoDecoder_Start(codec_);
    if (err != AV_ERR_OK) {
        OH_LOG_WARN(LOG_APP, "启动解码器失败：%{public}s %{public}dx%{public}d lowLatency=%{public}d，错误 %{public}d",
                    mime, width, height, lowLatency ? 1 : 0, err);
        destroyCodec();
        return false;
    }
    streamW_.store(width, std::memory_order_relaxed);
    streamH_.store(height, std::memory_order_relaxed);
    OH_LOG_INFO(LOG_APP, "解码器就绪：%{public}s %{public}dx%{public}d lowLatency=%{public}d",
                name && *name ? name : mime, width, height, lowLatency ? 1 : 0);
    return true;
}

bool VideoDecoder::createCodec(const char *mime, OHNativeWindow *window, int width, int height, int fps) {
    auto *cap = hardwareCapability(mime);
    const char *name = cap ? OH_AVCapability_GetName(cap) : nullptr;
    bool disableLowLatency = false;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        disableLowLatency = lowLatencyDisabled_;
    }
    bool preferLowLatency = cap && OH_AVCapability_IsFeatureSupported(cap, VIDEO_LOW_LATENCY) && !disableLowLatency;
    if (preferLowLatency) {
        if (tryCreateCodec(mime, name, window, width, height, fps, true)) return true;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            lowLatencyDisabled_ = true;
        }
        OH_LOG_WARN(LOG_APP, "低延迟解码启动失败，自动降级标准模式重试：%{public}dx%{public}d", width, height);
    }
    if (name && *name && tryCreateCodec(mime, name, window, width, height, fps, false)) return true;
    return tryCreateCodec(mime, nullptr, window, width, height, fps, false);
}

void VideoDecoder::destroyCodec() {
    if (!codec_) return;
    {
        std::unique_lock<std::mutex> lock(mutex_);
        activeCodecGen_ = 0;
        cv_.wait(lock, [this] { return renderingOutputs_ == 0; });
        inputs_.clear();
        outputSize_.reset();
        submittedAt_.clear();
        fault_ = false;
    }
    OH_VideoDecoder_Stop(codec_);
    OH_VideoDecoder_Destroy(codec_);
    codec_ = nullptr;
    codecCtx_.reset();
}

void VideoDecoder::feedLoop(bool hevc, int width, int height, int fps) {
    OHNativeWindow *output = nullptr;
    std::optional<uint32_t> last;
    std::optional<Frame> pending;
    StreamShape configured{width, height};
    bool shapeKnown = false;
    int64_t pts = 0;
    for (;;) {
        std::unique_lock<std::mutex> lock(mutex_);
        cv_.wait(lock, [&] {
            return !running_ || window_ != output || fault_ || queueReset_ || outputSize_ ||
                   (pending ? !inputs_.empty() : output && !frames_.empty());
        });
        if (!running_) break;
        if (window_ != output || fault_) {
            bool ask = fault_ || output != nullptr;
            output = window_;
            waitingForKeyframe_ = true;
            fault_ = false;
            last.reset();
            pending.reset();
            lock.unlock();
            destroyCodec();
            if (ask && output) requestKeyframe(true);
            continue;
        }
        if (outputSize_) {
            streamW_.store(outputSize_->first, std::memory_order_relaxed);
            streamH_.store(outputSize_->second, std::memory_order_relaxed);
            outputSize_.reset();
        }
        if (queueReset_) {
            pending.reset();
            last.reset();
            queueReset_ = false;
        }
        if (!pending) {
            if (!output || frames_.empty()) continue;
            Frame frame = std::move(frames_.front());
            frames_.pop_front();
            bool needKey = waitingForKeyframe_;
            lock.unlock();
            const auto *data = frame.data.data();
            const size_t size = frame.data.size();
            frame.key = frame.key || isAnnexBKeyframe(hevc, data, size);
            bool nextHevc = hevc;
            auto parsed = frame.key ? parseStreamShape(hevc, data, size) : std::nullopt;
            if (!parsed && isAnnexBKeyframe(!hevc, data, size)) {
                parsed = parseStreamShape(!hevc, data, size);
                if (parsed) {
                    nextHevc = !hevc;
                    frame.key = true;
                }
            }
            if (!frame.key && (needKey || !codec_ || (last && frame.id != *last + 1u))) {
                {
                    std::lock_guard<std::mutex> guard(mutex_);
                    waitingForKeyframe_ = true;
                }
                requestKeyframe(true);
                continue;
            }
            if (frame.key) {
                bool shapeChanged = parsed && (parsed->width != configured.width || parsed->height != configured.height ||
                    (shapeKnown && (parsed->chroma444 != configured.chroma444 || parsed->bitDepth != configured.bitDepth)));
                bool rebuild = !codec_ || nextHevc != hevc || shapeChanged;
                if (parsed) {
                    configured = *parsed;
                    shapeKnown = true;
                } else if (nextHevc != hevc) {
                    configured = {width, height};
                    shapeKnown = false;
                }
                hevc = nextHevc;
                if (rebuild) {
                    destroyCodec();
                    if (!createCodec(videoMime(hevc), output, configured.width, configured.height, fps)) {
                        {
                            std::lock_guard<std::mutex> guard(mutex_);
                            waitingForKeyframe_ = true;
                        }
                        requestKeyframe(true);
                        continue;
                    }
                }
            }
            pending = std::move(frame);
            continue;
        }
        if (inputs_.empty()) continue;
        InputSlot slot = inputs_.front();
        inputs_.pop_front();
        pts += std::max(1LL, 1000000LL / fps);
        submittedAt_[pts] = Clock::now();
        if (submittedAt_.size() > kDecodeSamples) submittedAt_.erase(submittedAt_.begin());
        lock.unlock();

        uint32_t flags = pending->key ? AVCODEC_BUFFER_FLAGS_SYNC_FRAME : AVCODEC_BUFFER_FLAGS_NONE;
        auto err = pushInput(codec_, slot.index, slot.buffer, pending->data.data(), pending->data.size(), pts, flags);
        if (err != AV_ERR_OK) {
            OH_LOG_WARN(LOG_APP, "提交视频帧失败：%{public}d", err);
            fail(slot.gen);
        } else {
            last = pending->id;
            if (pending->key) {
                std::lock_guard<std::mutex> guard(mutex_);
                if (!queueReset_) waitingForKeyframe_ = false;
            }
        }
        pending.reset();
    }
    destroyCodec();
}

void VideoDecoder::fail(uint64_t gen) {
    bool downgraded = false;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (activeCodecGen_ != gen || !running_) return;
        if (codecLowLatency_ && !lowLatencyDisabled_) {
            lowLatencyDisabled_ = true;
            downgraded = true;
        }
        fault_ = true;
    }
    if (downgraded) OH_LOG_WARN(LOG_APP, "低延迟解码运行期报错，重建时自动降级标准模式");
    cv_.notify_all();
}

void VideoDecoder::onCodecError(OH_AVCodec *, int32_t errorCode, void *userData) {
    auto &ctx = *static_cast<CallbackCtx *>(userData);
    OH_LOG_WARN(LOG_APP, "解码回调错误：%{public}d", errorCode);
    ctx.decoder.fail(ctx.gen);
}

void VideoDecoder::onStreamChanged(OH_AVCodec *, OH_AVFormat *format, void *userData) {
    if (!format) return;
    auto &ctx = *static_cast<CallbackCtx *>(userData);
    auto &self = ctx.decoder;
    int32_t w = 0, h = 0;
    if (!OH_AVFormat_GetIntValue(format, OH_MD_KEY_VIDEO_PIC_WIDTH, &w) ||
        !OH_AVFormat_GetIntValue(format, OH_MD_KEY_VIDEO_PIC_HEIGHT, &h) || w <= 0 || h <= 0) {
        OH_AVFormat_GetIntValue(format, OH_MD_KEY_WIDTH, &w);
        OH_AVFormat_GetIntValue(format, OH_MD_KEY_HEIGHT, &h);
    }
    if (w <= 0 || h <= 0) return;
    {
        std::lock_guard<std::mutex> lock(self.mutex_);
        if (self.activeCodecGen_ != ctx.gen || !self.running_) return;
        self.outputSize_.emplace(w, h);
    }
    self.cv_.notify_all();
}

void VideoDecoder::onNeedInputBuffer(OH_AVCodec *, uint32_t index, OH_AVBuffer *buffer, void *userData) {
    if (!buffer) return;
    auto &ctx = *static_cast<CallbackCtx *>(userData);
    auto &self = ctx.decoder;
    {
        std::lock_guard<std::mutex> lock(self.mutex_);
        if (self.activeCodecGen_ != ctx.gen || !self.running_) return;
        self.inputs_.push_back({ctx.gen, index, buffer});
    }
    self.cv_.notify_all();
}

void VideoDecoder::onNewOutputBuffer(OH_AVCodec *codec, uint32_t index, OH_AVBuffer *buffer, void *userData) {
    auto &ctx = *static_cast<CallbackCtx *>(userData);
    auto &self = ctx.decoder;
    {
        std::lock_guard<std::mutex> lock(self.mutex_);
        if (self.activeCodecGen_ != ctx.gen || !self.running_) return;
        ++self.renderingOutputs_;
    }

    OH_AVCodecBufferAttr attr{};
    bool hasAttr = buffer && OH_AVBuffer_GetBufferAttr(buffer, &attr) == AV_ERR_OK;
    const auto now = Clock::now();
    std::optional<Clock::time_point> submitted;
    if (hasAttr) {
        std::lock_guard<std::mutex> lock(self.mutex_);
        auto found = self.submittedAt_.find(attr.pts);
        if (found != self.submittedAt_.end()) {
            submitted = found->second;
            self.submittedAt_.erase(found);
        }
    }
    bool picture = hasAttr && !(attr.flags & (AVCODEC_BUFFER_FLAGS_CODEC_DATA | AVCODEC_BUFFER_FLAGS_EOS)) &&
                   (attr.size > 0 || submitted.has_value());
    bool rendered = false;
    if (picture) rendered = OH_VideoDecoder_RenderOutputBuffer(codec, index) == AV_ERR_OK;
    if (!rendered) OH_VideoDecoder_FreeOutputBuffer(codec, index);
    {
        std::lock_guard<std::mutex> lock(self.mutex_);
        if (rendered && self.activeCodecGen_ == ctx.gen) {
            self.decodedFrames_.fetch_add(1, std::memory_order_relaxed);
            if (submitted) {
                double sample = std::chrono::duration<double, std::milli>(now - *submitted).count();
                double prev = self.decodeMs_.load(std::memory_order_relaxed);
                self.decodeMs_.store(prev > 0 ? prev * 0.85 + sample * 0.15 : sample, std::memory_order_relaxed);
            }
        }
        --self.renderingOutputs_;
    }
    self.cv_.notify_all();
}

std::string VideoDecoder::queryCodecCapabilitiesJson() {
    auto h264 = summarize(hardwareCapability(videoMime(false)));
    auto hevc = summarize(hardwareCapability(videoMime(true)));
    std::ostringstream out;
    out << std::boolalpha << "{\"h264Decoder\":";
    if (h264.name.empty()) out << "null"; else writeJsonString(out, h264.name);
    out << ",\"h264LowLatency\":" << h264.lowLatency << ",\"h264MaxRealTime\":";
    writeJsonString(out, h264.maxRealTime);
    out << ",\"hevcDecoder\":";
    if (hevc.name.empty()) out << "null"; else writeJsonString(out, hevc.name);
    out << ",\"hevcLowLatency\":" << hevc.lowLatency << ",\"hevcMaxRealTime\":";
    writeJsonString(out, hevc.maxRealTime);
    out << ",\"hevcAvailable\":" << !hevc.name.empty()
        << ",\"hevc444Available\":" << hardwareHevc444(hevc.name) << '}';
    return out.str();
}
