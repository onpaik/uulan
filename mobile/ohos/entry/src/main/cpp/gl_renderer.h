#pragma once

#include <atomic>
#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <memory>
#include <mutex>
#include <optional>
#include <thread>
#include <unordered_map>
#include <vector>

#include <native_window/external_window.h>

class GlRenderer {
public:
    GlRenderer();
    ~GlRenderer();

    OHNativeWindow *inputWindow();
    void attachWindow(OHNativeWindow *win, int w, int h);
    void resizeWindow(int w, int h, OHNativeWindow *win = nullptr);
    void detachWindowSync(OHNativeWindow *win = nullptr);
    void setPlacement(float left, float top, float width, float height);
    void setSourceSize(int width, int height);
    void setCursorShape(uint32_t id, int hotX, int hotY, int w, int h, const uint8_t *bgra, size_t len);
    void setCursorId(uint32_t id);
    void setCursorState(float normX, float normY, bool visible);
    void clearCursors();
    void resetFrame();
    uint64_t renderedFrames() const { return renderedFrames_.load(std::memory_order_relaxed); }

private:
    struct Rect {
        float left = 0;
        float top = 0;
        float width = 1;
        float height = 1;
    };

    struct Cursor {
        int hotX = 0;
        int hotY = 0;
        int width = 0;
        int height = 0;
        std::vector<uint8_t> rgba;
    };

    void renderLoop();
    static void onFrameAvailable(void *context);

    std::mutex mutex_;
    std::condition_variable cv_;
    bool stopping_ = false;
    bool ready_ = false;
    bool dirty_ = false;
    bool frameAvailable_ = false;
    uint64_t frameRevision_ = 0;
    uint64_t appliedFrameRevision_ = 0;
    uint64_t windowRevision_ = 0;
    uint64_t appliedRevision_ = 0;
    OHNativeWindow *inputWindow_ = nullptr;
    std::shared_ptr<OHNativeWindow> targetWindow_;
    int windowW_ = 0;
    int windowH_ = 0;
    int sourceW_ = 0;
    Rect placement_;
    float cursorX_ = 0.5f;
    float cursorY_ = 0.5f;
    bool cursorVisible_ = false;
    std::optional<uint32_t> cursorId_;
    std::unordered_map<uint32_t, std::shared_ptr<const Cursor>> cursors_;
    std::atomic<uint64_t> renderedFrames_{0};
    std::thread thread_;
};
