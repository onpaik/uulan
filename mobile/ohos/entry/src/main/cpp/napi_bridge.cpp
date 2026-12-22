#include <atomic>
#include <charconv>
#include <cctype>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <memory>
#include <mutex>
#include <sstream>
#include <string>
#include <string_view>
#include <utility>
#include <variant>
#include <vector>
#include <functional>
#include <unistd.h>

#include <ace/xcomponent/native_interface_xcomponent.h>
#include <hilog/log.h>
#include <napi/native_api.h>

#include "audio_player.h"
#include "gl_renderer.h"
#include "uulan_mobile.h"
#include "video_decoder.h"

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x3200
#define LOG_TAG "UulanBridge"

namespace {

std::mutex configMutex;
std::string configPath;

size_t topLevelJsonValue(const std::string &json, std::string_view key) {
    int depth = 0;
    for (size_t pos = 0; pos < json.size(); ++pos) {
        char c = json[pos];
        if (c == '{' || c == '[') ++depth;
        if (c == '}' || c == ']') --depth;
        if (c != '"') continue;

        size_t from = ++pos;
        while (pos < json.size() && json[pos] != '"') {
            pos += json[pos] == '\\' ? 2 : 1;
        }
        if (pos >= json.size()) break;
        if (depth != 1 || std::string_view(json).substr(from, pos - from) != key) continue;
        size_t value = pos + 1;
        while (value < json.size() && std::isspace(static_cast<unsigned char>(json[value]))) ++value;
        if (value >= json.size() || json[value] != ':') continue;
        ++value;
        while (value < json.size() && std::isspace(static_cast<unsigned char>(json[value]))) ++value;
        return value;
    }
    return json.size();
}

bool jsonValueEnds(const std::string &json, size_t pos) {
    if (pos == json.size()) return true;
    return json[pos] == ',' || json[pos] == '}' || std::isspace(static_cast<unsigned char>(json[pos]));
}

template <typename T>
bool extractTopLevelJsonNumber(const std::string &json, std::string_view key, T &out) {
    size_t pos = topLevelJsonValue(json, key);
    T value{};
    auto converted = std::from_chars(json.data() + pos, json.data() + json.size(), value);
    if (converted.ec != std::errc{} || !jsonValueEnds(json, converted.ptr - json.data())) return false;
    out = value;
    return true;
}

bool extractTopLevelJsonInt(const std::string &json, std::string_view key, int &out) {
    return extractTopLevelJsonNumber(json, key, out);
}

bool extractTopLevelJsonUint(const std::string &json, std::string_view key, uint64_t &out) {
    return extractTopLevelJsonNumber(json, key, out);
}

bool extractTopLevelJsonBool(const std::string &json, std::string_view key, bool &out) {
    size_t pos = topLevelJsonValue(json, key);
    if (json.compare(pos, 4, "true") == 0 && jsonValueEnds(json, pos + 4)) {
        out = true;
        return true;
    }
    if (json.compare(pos, 5, "false") == 0 && jsonValueEnds(json, pos + 5)) {
        out = false;
        return true;
    }
    return false;
}

std::string escapeJsonString(const std::string &s) {
    constexpr char hex[] = "0123456789abcdef";
    std::string out;
    out.reserve(s.size());
    for (unsigned char c : s) {
        switch (c) {
            case '"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (c < 0x20) {
                    out += "\\u00";
                    out += hex[c >> 4];
                    out += hex[c & 15];
                } else {
                    out += static_cast<char>(c);
                }
        }
    }
    return out;
}

std::string takeRustString(char *raw, const char *fallback = "") {
    if (!raw) return fallback;
    std::string result(raw);
    uulan_free_string(raw);
    return result;
}

struct SessionHolder {
    UulanNet *net;
    uint64_t epoch;
    uint64_t viewerId = 0;
    bool filesBound = false;
    std::atomic<bool> active{true};

    SessionHolder(UulanNet *net, uint64_t epoch) : net(net), epoch(epoch) {}
    ~SessionHolder() { uulan_net_free(net); }
};

struct CallbackCtx {
    std::shared_ptr<SessionHolder> session;
};

struct SessionEvent {
    uint64_t epoch;
    uint64_t subscription;
    std::string json;
};

class SessionManager {
public:
    static SessionManager &instance() {
        static SessionManager s;
        return s;
    }

    GlRenderer &renderer() { return renderer_; }

    uint64_t beginConnect() {
        std::lock_guard<std::mutex> lock(mutex_);
        pendingEpoch_ = ++nextEpoch_;
        return pendingEpoch_;
    }

    bool finishConnect(uint64_t epoch) {
        std::lock_guard<std::mutex> lock(mutex_);
        if (pendingEpoch_ != epoch) return false;
        pendingEpoch_ = 0;
        return true;
    }

    std::string connect(const std::string &paramsJson, uint64_t epoch, std::string &error) {
        {
            std::lock_guard<std::mutex> lifecycle(lifecycleMutex_);
            std::shared_ptr<SessionHolder> old;
            {
                std::lock_guard<std::mutex> lock(mutex_);
                if (pendingEpoch_ != epoch) return {};
                old = takeCurrentLocked();
            }
            stopSession(old);
        }

        char *rawError = nullptr;
        UulanNet *net = uulan_net_connect(paramsJson.c_str(), &rawError);
        if (!net) {
            error = takeRustString(rawError, "连接失败");
            return {};
        }
        auto session = std::make_shared<SessionHolder>(net, epoch);
        std::string info = takeRustString(uulan_net_info(net), "{}");
        bool hevc = true, wantAudio = true;
        int w = 1920, h = 1080, fps = 60;
        extractTopLevelJsonBool(info, "hevc", hevc);
        extractTopLevelJsonBool(info, "audio", wantAudio);
        extractTopLevelJsonInt(info, "width", w);
        extractTopLevelJsonInt(info, "height", h);
        extractTopLevelJsonInt(info, "fps", fps);
        extractTopLevelJsonUint(info, "token", session->viewerId);

        std::lock_guard<std::mutex> lifecycle(lifecycleMutex_);
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (pendingEpoch_ != epoch) {
                uulan_net_close(net);
                return {};
            }
        }
        OHNativeWindow *output = renderer_.inputWindow();
        if (!output) {
            uulan_net_close(net);
            error = "视频渲染初始化失败";
            return {};
        }
        renderer_.clearCursors();
        renderer_.resetFrame();
        renderer_.setSourceSize(w, h);
        decoder_.setOutputWindow(output);
        decoder_.setKeyframeCallback([weak = std::weak_ptr<SessionHolder>(session)](bool throttled) {
            if (auto source = weak.lock(); source && source->active.load(std::memory_order_acquire)) {
                uulan_net_request_keyframe(source->net, throttled);
            }
        });
        decoder_.start(hevc, w, h, fps);
        if (wantAudio) {
            uint32_t rate = 48000;
            uint16_t channels = 2;
            uulan_net_audio_format(net, &rate, &channels);
            audio_.start(net, rate, channels);
        }

        bool installed = false;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (pendingEpoch_ == epoch) {
                currentHolder_ = session;
                eventEpoch_ = epoch;
                closedReason_.clear();
                closedFlags_ = 0;
                notice_.clear();
                streamW_ = w;
                streamH_ = h;
                installed = true;
            }
        }
        if (!installed) {
            session->active.store(false, std::memory_order_release);
            stopSession(session);
            return {};
        }
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (session->viewerId != 0) {
                uulan_viewer_bind_net(session->viewerId, net);
                session->filesBound = true;
            }
        }
        uulan_net_start(net, new CallbackCtx{session}, &SessionManager::onFrame, &SessionManager::onEvent,
                        &SessionManager::onRelease);
        return info;
    }

    void disconnect() {
        std::lock_guard<std::mutex> lifecycle(lifecycleMutex_);
        std::shared_ptr<SessionHolder> old;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            pendingEpoch_ = 0;
            old = takeCurrentLocked();
        }
        stopSession(old);
    }

    void cancelConnecting() {
        std::lock_guard<std::mutex> lifecycle(lifecycleMutex_);
        std::shared_ptr<SessionHolder> session;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (pendingEpoch_ != 0 && currentHolder_ && currentHolder_->epoch == pendingEpoch_) {
                session = takeCurrentLocked();
            }
            pendingEpoch_ = 0;
        }
        stopSession(session);
    }

    void sendMouseMove(uint16_t x, uint16_t y) { withNet(uulan_net_mouse_move, x, y); }
    void sendMouseRelative(int32_t dx, int32_t dy) { withNet(uulan_net_mouse_relative, dx, dy); }
    void sendMouseButton(uint8_t button, bool down, uint16_t x, uint16_t y, bool here) {
        withNet(uulan_net_mouse_button, button, down, x, y, here);
    }
    void sendScroll(int16_t dx, int16_t dy, bool precise) { withNet(uulan_net_scroll, dx, dy, precise ? 1 : 0); }
    void sendKey(uint16_t scancode, bool down) { withNet(uulan_net_key, scancode, down); }
    void sendClipboard(const std::string &text) { withNet(uulan_net_clipboard, text.c_str()); }
    void releaseAll() { withNet(uulan_net_release_all); }
    void setViewport(uint32_t w, uint32_t h) {
        if (w > 0 && h > 0) withNet(uulan_net_viewport, w, h);
    }
    void requestKeyframe(bool throttled) { withNet(uulan_net_request_keyframe, throttled); }
    void setPrivacyMode(uint8_t mode) { withNet(uulan_net_privacy_mode, mode); }
    void syncPrivacyImage() { withNet(uulan_net_sync_privacy_image); }
    std::shared_ptr<SessionHolder> fileSession() {
        std::lock_guard<std::mutex> lock(mutex_);
        return currentHolder_;
    }

    std::shared_ptr<SessionHolder> fileSession(uint64_t viewer, uint64_t epoch = 0) {
        std::lock_guard<std::mutex> lock(mutex_);
        if (!currentHolder_ || viewer == 0 || currentHolder_->viewerId != viewer ||
            (epoch != 0 && currentHolder_->epoch != epoch)) return nullptr;
        return currentHolder_;
    }

    bool isFileSession(const std::shared_ptr<SessionHolder> &session) {
        std::lock_guard<std::mutex> lock(mutex_);
        return session && currentHolder_ == session;
    }

    std::string connectFiles(const std::shared_ptr<SessionHolder> &session, const std::string &host,
                             uint16_t port, uint32_t token) {
        std::lock_guard<std::mutex> fileLock(fileConnectionMutex_);
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (!session || currentHolder_ != session) return "文件连接已取消";
            uulan_viewer_bind_net(session->viewerId, session->net);
        }
        char *error = nullptr;
        bool connected = uulan_viewer_file_connect(session->viewerId, host.c_str(), port, token, &error);
        std::string reason = takeRustString(error, "无法建立文件连接");
        std::lock_guard<std::mutex> lock(mutex_);
        if (currentHolder_ != session) {
            uulan_viewer_file_close(session->viewerId);
            if (currentHolder_ && currentHolder_->viewerId == session->viewerId) {
                uulan_viewer_bind_net(currentHolder_->viewerId, currentHolder_->net);
            }
            return "文件连接已取消";
        }
        return connected ? std::string{} : reason;
    }

    void closeFiles(const std::shared_ptr<SessionHolder> &session) {
        std::lock_guard<std::mutex> fileLock(fileConnectionMutex_);
        std::lock_guard<std::mutex> lock(mutex_);
        if (session && currentHolder_ == session) uulan_viewer_file_close(session->viewerId);
    }

    template <typename F, typename... Args>
    bool runFileCommand(const std::shared_ptr<SessionHolder> &session, F command, Args... args) {
        std::lock_guard<std::mutex> lock(mutex_);
        return session && currentHolder_ == session && command(session->viewerId, args...);
    }

    bool isPaste(uint16_t scancode) {
        std::lock_guard<std::mutex> lock(mutex_);
        return currentHolder_ && uulan_net_is_paste(currentHolder_->net, scancode);
    }

    void setVisible(bool visible) {
        withNet([](UulanNet *net, bool shown) {
            uulan_net_visible(net, shown);
            if (shown) uulan_net_request_keyframe(net, false);
            else uulan_net_release_all(net);
        }, visible);
    }

    void setEventCallback(napi_env env, napi_value callback) {
        napi_threadsafe_function next = nullptr;
        if (callback) {
            napi_value name = nullptr;
            napi_create_string_utf8(env, "uulan_events", NAPI_AUTO_LENGTH, &name);
            if (napi_create_threadsafe_function(env, callback, nullptr, name, 0, 1, nullptr, nullptr,
                                                nullptr, &SessionManager::deliverEvent, &next) != napi_ok) return;
            napi_unref_threadsafe_function(env, next);
        }
        napi_threadsafe_function old = nullptr;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (!next && eventEnv_ != env) return;
            old = std::exchange(eventCallback_, next);
            eventEnv_ = next ? env : nullptr;
            ++subscription_;
        }
        if (old) napi_release_threadsafe_function(old, napi_tsfn_abort);
    }

    std::string getStateJson() {
        uint64_t frames = 0, bytes = 0, rttUs = 0, epoch = 0;
        uint32_t closedFlags = 0;
        bool connected;
        int w, h;
        std::string closedReason, notice;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            connected = static_cast<bool>(currentHolder_);
            if (currentHolder_) uulan_net_stats(currentHolder_->net, &frames, &bytes, &rttUs);
            epoch = eventEpoch_;
            closedFlags = closedFlags_;
            int decodedW = decoder_.streamWidth();
            int decodedH = decoder_.streamHeight();
            w = decodedW > 0 ? decodedW : streamW_;
            h = decodedH > 0 ? decodedH : streamH_;
            if (connected) renderer_.setSourceSize(w, h);
            closedReason = closedReason_;
            notice.swap(notice_);
        }

        std::ostringstream out;
        out << "{\"connected\":" << (connected ? "true" : "false")
            << ",\"streamW\":" << w << ",\"streamH\":" << h
            << ",\"frames\":" << frames << ",\"bytes\":" << bytes << ",\"rttUs\":" << rttUs
            << ",\"decodedFrames\":" << decoder_.decodedFrames()
            << ",\"renderedFrames\":" << renderer_.renderedFrames()
            << ",\"decodeMs\":" << decoder_.decodeMs()
            << ",\"epoch\":" << epoch << ",\"closedFlags\":" << closedFlags
            << ",\"closedReason\":\"" << escapeJsonString(closedReason)
            << "\",\"notice\":\"" << escapeJsonString(notice) << "\"}";
        return out.str();
    }

private:
    template <typename F, typename... Args>
    void withNet(F function, Args... args) {
        std::lock_guard<std::mutex> lock(mutex_);
        if (currentHolder_) function(currentHolder_->net, args...);
    }

    std::shared_ptr<SessionHolder> takeCurrentLocked() {
        if (currentHolder_) currentHolder_->active.store(false, std::memory_order_release);
        eventEpoch_ = 0;
        return std::move(currentHolder_);
    }

    void stopSession(const std::shared_ptr<SessionHolder> &session) {
        if (!session) return;
        audio_.stop();
        decoder_.setKeyframeCallback(nullptr);
        decoder_.stop();
        renderer_.clearCursors();
        if (session->filesBound) uulan_viewer_file_close(session->viewerId);
        uulan_net_close(session->net);
    }

    void pushEvent(uint64_t epoch, uint32_t kind, uint32_t a, uint32_t b, uint32_t c,
                   uint32_t d, uint32_t e, const std::string &text) {
        if (!eventCallback_) return;
        std::ostringstream out;
        out << "{\"epoch\":" << epoch << ",\"kind\":" << kind << ",\"a\":" << a << ",\"b\":" << b
            << ",\"c\":" << c << ",\"d\":" << d << ",\"e\":" << e
            << ",\"text\":\"" << escapeJsonString(text) << "\"}";
        auto *event = new SessionEvent{epoch, subscription_, out.str()};
        if (napi_call_threadsafe_function(eventCallback_, event, napi_tsfn_nonblocking) != napi_ok) delete event;
    }

    static void deliverEvent(napi_env env, napi_value callback, void *, void *data) {
        std::unique_ptr<SessionEvent> event(static_cast<SessionEvent *>(data));
        if (!env || !callback || !event) return;
        auto &self = instance();
        {
            std::lock_guard<std::mutex> lock(self.mutex_);
            if (event->epoch != self.eventEpoch_ || event->subscription != self.subscription_) return;
        }
        napi_value arg = nullptr, receiver = nullptr;
        if (napi_create_string_utf8(env, event->json.data(), event->json.size(), &arg) != napi_ok ||
            napi_get_undefined(env, &receiver) != napi_ok) return;
        napi_call_function(env, receiver, callback, 1, &arg, nullptr);
    }

    static void onFrame(void *raw, const uint8_t *data, size_t len, uint32_t id, bool key) {
        auto &self = instance();
        const auto &session = static_cast<CallbackCtx *>(raw)->session;
        std::lock_guard<std::mutex> lock(self.mutex_);
        if (self.currentHolder_ == session) self.decoder_.enqueueFrame(data, len, id, key);
    }

    static void onEvent(void *raw, uint32_t kind, uint32_t a, uint32_t b, uint32_t c,
                        uint32_t d, uint32_t e, const uint8_t *data, size_t len) {
        auto &self = instance();
        const auto &session = static_cast<CallbackCtx *>(raw)->session;
        if (kind == UULAN_EV_CLOSED) {
            std::lock_guard<std::mutex> lifecycle(self.lifecycleMutex_);
            {
                std::lock_guard<std::mutex> lock(self.mutex_);
                if (self.currentHolder_ != session) return;
                self.closedReason_ = data && len ? std::string(reinterpret_cast<const char *>(data), len) : "连接已断开";
                self.closedFlags_ = a;
                session->active.store(false, std::memory_order_release);
                self.currentHolder_.reset();
                self.pushEvent(session->epoch, kind, a, b, c, d, e, self.closedReason_);
            }
            self.stopSession(session);
            return;
        }

        std::lock_guard<std::mutex> lock(self.mutex_);
        if (self.currentHolder_ != session) return;
        if (kind == UULAN_EV_CURSOR_SHAPE) {
            self.renderer_.setCursorShape(a, static_cast<int32_t>(b), static_cast<int32_t>(c),
                                          static_cast<int>(d), static_cast<int>(e), data, len);
            return;
        }
        if (kind == UULAN_EV_CURSOR_SET) {
            self.renderer_.setCursorId(a);
            return;
        }
        std::string text;
        if (data && len) text.assign(reinterpret_cast<const char *>(data), len);
        if (kind == UULAN_EV_STREAM_SIZE && a > 0 && b > 0) {
            self.streamW_ = static_cast<int>(a);
            self.streamH_ = static_cast<int>(b);
            self.renderer_.setSourceSize(self.streamW_, self.streamH_);
        }
        if (kind == UULAN_EV_NOTICE) self.notice_ = text;
        self.pushEvent(session->epoch, kind, a, b, c, d, e, text);
    }

    static void onRelease(void *raw) {
        delete static_cast<CallbackCtx *>(raw);
    }

    std::mutex lifecycleMutex_;
    std::mutex fileConnectionMutex_;
    std::mutex mutex_;
    std::shared_ptr<SessionHolder> currentHolder_;
    uint64_t nextEpoch_ = 0;
    uint64_t pendingEpoch_ = 0;
    uint64_t eventEpoch_ = 0;
    uint64_t subscription_ = 0;
    napi_env eventEnv_ = nullptr;
    napi_threadsafe_function eventCallback_ = nullptr;
    int streamW_ = 0;
    int streamH_ = 0;
    std::string closedReason_;
    uint32_t closedFlags_ = 0;
    std::string notice_;

    GlRenderer renderer_;
    VideoDecoder decoder_;
    AudioPlayer audio_;
};

void onSurfaceCreatedCB(OH_NativeXComponent *component, void *window) {
    auto &manager = SessionManager::instance();
    uint64_t w = 0, h = 0;
    if (component) OH_NativeXComponent_GetXComponentSize(component, window, &w, &h);
    manager.renderer().attachWindow(static_cast<OHNativeWindow *>(window), static_cast<int>(w), static_cast<int>(h));
}

void onSurfaceChangedCB(OH_NativeXComponent *component, void *window) {
    uint64_t w = 0, h = 0;
    if (component && OH_NativeXComponent_GetXComponentSize(component, window, &w, &h) == OH_NATIVEXCOMPONENT_RESULT_SUCCESS) {
        SessionManager::instance().renderer().resizeWindow(
            static_cast<int>(w), static_cast<int>(h), static_cast<OHNativeWindow *>(window));
    }
}

void onSurfaceDestroyedCB(OH_NativeXComponent *, void *window) {
    SessionManager::instance().renderer().detachWindowSync(static_cast<OHNativeWindow *>(window));
}

void dispatchTouchEventCB(OH_NativeXComponent * /*component*/, void * /*window*/) {
    // 触摸手势在 ArkUI 层处理，便于坐标映射与长按/双击/双指滚轮识别
}

OH_NativeXComponent_Callback g_xcomponentCb = {
    onSurfaceCreatedCB,
    onSurfaceChangedCB,
    onSurfaceDestroyedCB,
    dispatchTouchEventCB,
};

// ---- N-API 辅助函数 ----

std::string getStringArg(napi_env env, napi_value val) {
    size_t len = 0;
    if (napi_get_value_string_utf8(env, val, nullptr, 0, &len) != napi_ok) {
        return {};
    }
    std::string out(len + 1, '\0');
    napi_get_value_string_utf8(env, val, out.data(), out.size(), &len);
    out.resize(len);
    return out;
}

int64_t getIntArg(napi_env env, napi_value val, int64_t def = 0) {
    int64_t out = def;
    napi_get_value_int64(env, val, &out);
    return out;
}

bool getBoolArg(napi_env env, napi_value val, bool def = false) {
    bool out = def;
    napi_get_value_bool(env, val, &out);
    return out;
}

napi_value makeString(napi_env env, const std::string &s) {
    napi_value v = nullptr;
    napi_create_string_utf8(env, s.c_str(), s.size(), &v);
    return v;
}

napi_value makeUndefined(napi_env env) {
    napi_value v = nullptr;
    napi_get_undefined(env, &v);
    return v;
}

// ---- 导出的 N-API 方法 ----

napi_value napiInit(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2]{};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string dataDir = argc >= 1 ? getStringArg(env, args[0]) : "";
    std::string dlDir = argc >= 2 ? getStringArg(env, args[1]) : "";
    uulan_mobile_init(dataDir.c_str(), dlDir.c_str());
    if (!dataDir.empty()) {
        std::lock_guard<std::mutex> lock(configMutex);
        configPath = dataDir + "/config.json";
    }
    return makeUndefined(env);
}

struct DiscoverAsync {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    uint16_t port = 0;
    std::string savedJson;
    uint32_t timeoutMs = 800;
    std::string result;
};

napi_value napiDiscover(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3]{};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    auto *req = new DiscoverAsync();
    req->port = argc >= 1 ? static_cast<uint16_t>(getIntArg(env, args[0], 0)) : 0;
    req->savedJson = argc >= 2 ? getStringArg(env, args[1]) : "";
    req->timeoutMs = argc >= 3 ? static_cast<uint32_t>(getIntArg(env, args[2], 800)) : 800;

    napi_value promise = nullptr;
    napi_create_promise(env, &req->deferred, &promise);

    napi_value workName = makeString(env, "uulan_discover");
    napi_create_async_work(
        env, nullptr, workName,
        [](napi_env /*env*/, void *data) {
            auto *r = static_cast<DiscoverAsync *>(data);
            const char *saved = r->savedJson.empty() ? nullptr : r->savedJson.c_str();
            char *raw = uulan_mobile_discover(r->port, saved, r->timeoutMs);
            if (raw) {
                r->result = raw;
                uulan_free_string(raw);
            } else {
                r->result = "[]";
            }
        },
        [](napi_env env, napi_status /*status*/, void *data) {
            auto *r = static_cast<DiscoverAsync *>(data);
            napi_resolve_deferred(env, r->deferred, makeString(env, r->result));
            napi_delete_async_work(env, r->work);
            delete r;
        },
        req, &req->work);
    napi_queue_async_work(env, req->work);
    return promise;
}

napi_value napiConfigLoad(napi_env env, napi_callback_info /*info*/) {
    std::lock_guard<std::mutex> lock(configMutex);
    if (!configPath.empty()) {
        std::ifstream file(configPath);
        if (file) {
            std::ostringstream json;
            json << file.rdbuf();
            if (!file.bad() && !json.str().empty()) return makeString(env, json.str());
        }
    }
    return makeString(env, takeRustString(uulan_mobile_config_load(), "{}"));
}

bool isConfigObject(napi_env env, napi_value json) {
    napi_value global = nullptr, jsonObject = nullptr, parse = nullptr, parsed = nullptr;
    if (napi_get_global(env, &global) != napi_ok ||
        napi_get_named_property(env, global, "JSON", &jsonObject) != napi_ok ||
        napi_get_named_property(env, jsonObject, "parse", &parse) != napi_ok) return false;
    auto status = napi_call_function(env, jsonObject, parse, 1, &json, &parsed);
    if (status == napi_pending_exception) {
        napi_value exception = nullptr;
        napi_get_and_clear_last_exception(env, &exception);
        return false;
    }
    napi_valuetype type = napi_undefined;
    bool array = false;
    return status == napi_ok && napi_typeof(env, parsed, &type) == napi_ok && type == napi_object &&
        napi_is_array(env, parsed, &array) == napi_ok && !array;
}

bool saveConfigJson(const std::string &json) {
    std::lock_guard<std::mutex> lock(configMutex);
    if (configPath.empty()) return uulan_mobile_config_save(json.c_str());
    std::string temp = configPath + ".XXXXXX";
    const int fd = mkstemp(temp.data());
    if (fd < 0) return false;
    FILE *file = fdopen(fd, "wb");
    if (!file) {
        close(fd);
        unlink(temp.c_str());
        return false;
    }
    const bool written = fwrite(json.data(), 1, json.size(), file) == json.size();
    const bool closed = fclose(file) == 0;
    if (written && closed && rename(temp.c_str(), configPath.c_str()) == 0) return true;
    unlink(temp.c_str());
    return false;
}

napi_value napiConfigSave(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1]{};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    bool ok = false;
    if (argc >= 1 && isConfigObject(env, args[0])) ok = saveConfigJson(getStringArg(env, args[0]));
    napi_value out = nullptr;
    napi_get_boolean(env, ok, &out);
    return out;
}

napi_value napiBuildParams(napi_env env, napi_callback_info info) {
    size_t argc = 6;
    napi_value args[6]{};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string settingsJson = argc >= 1 ? getStringArg(env, args[0]) : "{}";
    std::string password = argc >= 2 ? getStringArg(env, args[1]) : "";
    uint32_t displayId = argc >= 3 ? static_cast<uint32_t>(getIntArg(env, args[2], 0)) : 0;
    uint32_t nativeW = argc >= 4 ? static_cast<uint32_t>(getIntArg(env, args[3], 1920)) : 1920;
    uint32_t nativeH = argc >= 5 ? static_cast<uint32_t>(getIntArg(env, args[4], 1080)) : 1080;
    bool hevcAvail = argc >= 6 ? getBoolArg(env, args[5], true) : true;

    char *raw = uulan_mobile_build_params(
        settingsJson.c_str(), password.c_str(), displayId, nativeW, nativeH, hevcAvail);
    std::string out = raw ? raw : "{}";
    if (raw) uulan_free_string(raw);
    return makeString(env, out);
}

struct ConnectAsync {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    uint64_t epoch = 0;
    std::string paramsJson;
    std::string infoJson;
    std::string error;
};

void rejectConnect(napi_env env, napi_deferred deferred, const std::string &reason) {
    napi_value error = nullptr;
    napi_create_error(env, nullptr, makeString(env, reason), &error);
    napi_reject_deferred(env, deferred, error);
}

napi_value napiConnect(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1]{};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    auto req = std::make_unique<ConnectAsync>();
    req->paramsJson = argc >= 1 ? getStringArg(env, args[0]) : "{}";

    napi_value promise = nullptr;
    if (napi_create_promise(env, &req->deferred, &promise) != napi_ok) return nullptr;
    req->epoch = SessionManager::instance().beginConnect();

    napi_value workName = makeString(env, "uulan_connect");
    auto status = napi_create_async_work(
        env, nullptr, workName,
        [](napi_env /*env*/, void *data) {
            auto *r = static_cast<ConnectAsync *>(data);
            r->infoJson = SessionManager::instance().connect(r->paramsJson, r->epoch, r->error);
        },
        [](napi_env env, napi_status status, void *data) {
            std::unique_ptr<ConnectAsync> r(static_cast<ConnectAsync *>(data));
            bool current = SessionManager::instance().finishConnect(r->epoch);
            if (!current || status == napi_cancelled) {
                rejectConnect(env, r->deferred, "连接已取消");
            } else if (status != napi_ok || !r->error.empty() || r->infoJson.empty()) {
                rejectConnect(env, r->deferred, r->error.empty() ? "连接失败" : r->error);
            } else {
                napi_resolve_deferred(env, r->deferred, makeString(env, r->infoJson));
            }
            napi_delete_async_work(env, r->work);
        },
        req.get(), &req->work);
    if (status == napi_ok) status = napi_queue_async_work(env, req->work);
    if (status == napi_ok) {
        req.release();
    } else {
        SessionManager::instance().finishConnect(req->epoch);
        rejectConnect(env, req->deferred, "无法启动连接任务");
        if (req->work) napi_delete_async_work(env, req->work);
    }
    return promise;
}

napi_value napiDisconnect(napi_env env, napi_callback_info /*info*/) {
    SessionManager::instance().disconnect();
    return makeUndefined(env);
}

napi_value napiGetSessionState(napi_env env, napi_callback_info /*info*/) {
    return makeString(env, SessionManager::instance().getStateJson());
}

napi_value napiSendMouseMove(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2]{};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc >= 2) {
        int64_t x = getIntArg(env, args[0], 0);
        int64_t y = getIntArg(env, args[1], 0);
        if (x < 0) x = 0;
        if (x > 65535) x = 65535;
        if (y < 0) y = 0;
        if (y > 65535) y = 65535;
        SessionManager::instance().sendMouseMove(static_cast<uint16_t>(x), static_cast<uint16_t>(y));
    }
    return makeUndefined(env);
}

napi_value napiSendMouseButton(napi_env env, napi_callback_info info) {
    size_t argc = 5;
    napi_value args[5]{};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc >= 5) {
        uint8_t btn = static_cast<uint8_t>(getIntArg(env, args[0], 0));
        bool down = getBoolArg(env, args[1], false);
        int64_t x = getIntArg(env, args[2], 0);
        int64_t y = getIntArg(env, args[3], 0);
        bool here = getBoolArg(env, args[4], false);
        if (x < 0) x = 0;
        if (x > 65535) x = 65535;
        if (y < 0) y = 0;
        if (y > 65535) y = 65535;
        SessionManager::instance().sendMouseButton(
            btn, down, static_cast<uint16_t>(x), static_cast<uint16_t>(y), here);
    }
    return makeUndefined(env);
}

napi_value napiSendScroll(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3]{};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc >= 2) {
        int64_t dx = getIntArg(env, args[0], 0);
        int64_t dy = getIntArg(env, args[1], 0);
        const bool precise = argc >= 3 && getBoolArg(env, args[2]);
        SessionManager::instance().sendScroll(static_cast<int16_t>(dx), static_cast<int16_t>(dy), precise);
    }
    return makeUndefined(env);
}

napi_value napiSendKey(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2]{};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc >= 2) {
        uint16_t sc = static_cast<uint16_t>(getIntArg(env, args[0], 0));
        bool down = getBoolArg(env, args[1], false);
        SessionManager::instance().sendKey(sc, down);
    }
    return makeUndefined(env);
}

napi_value napiSendClipboard(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1]{};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc >= 1) {
        SessionManager::instance().sendClipboard(getStringArg(env, args[0]));
    }
    return makeUndefined(env);
}

napi_value napiReleaseAll(napi_env env, napi_callback_info /*info*/) {
    SessionManager::instance().releaseAll();
    return makeUndefined(env);
}

napi_value napiSetVisible(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1]{};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc >= 1) {
        SessionManager::instance().setVisible(getBoolArg(env, args[0], true));
    }
    return makeUndefined(env);
}

napi_value napiSetViewport(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2]{};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc >= 2) {
        uint32_t w = static_cast<uint32_t>(getIntArg(env, args[0], 0));
        uint32_t h = static_cast<uint32_t>(getIntArg(env, args[1], 0));
        SessionManager::instance().setViewport(w, h);
    }
    return makeUndefined(env);
}

napi_value napiRequestKeyframe(napi_env env, napi_callback_info /*info*/) {
    SessionManager::instance().requestKeyframe(false);
    return makeUndefined(env);
}

double getNumberArg(napi_env env, napi_value value) {
    double out = 0.0;
    napi_get_value_double(env, value, &out);
    return out;
}

napi_value napiSetEventCallback(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value callback = nullptr;
    napi_get_cb_info(env, info, &argc, &callback, nullptr, nullptr);
    napi_valuetype type = napi_undefined;
    if (argc) napi_typeof(env, callback, &type);
    if (type == napi_function || type == napi_null || type == napi_undefined) {
        SessionManager::instance().setEventCallback(env, type == napi_function ? callback : nullptr);
    }
    return makeUndefined(env);
}

napi_value napiSetPlacement(napi_env env, napi_callback_info info) {
    size_t argc = 4;
    napi_value args[4]{};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc == 4) {
        SessionManager::instance().renderer().setPlacement(
            getNumberArg(env, args[0]), getNumberArg(env, args[1]),
            getNumberArg(env, args[2]), getNumberArg(env, args[3]));
    }
    return makeUndefined(env);
}

napi_value napiSetCursorState(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3]{};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc == 3) {
        SessionManager::instance().renderer().setCursorState(
            getNumberArg(env, args[0]), getNumberArg(env, args[1]), getBoolArg(env, args[2]));
    }
    return makeUndefined(env);
}

napi_value napiQueryCodecs(napi_env env, napi_callback_info) {
    return makeString(env, VideoDecoder::queryCodecCapabilitiesJson());
}

napi_value napiCombos(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value host = nullptr;
    napi_get_cb_info(env, info, &argc, &host, nullptr, nullptr);
    auto hostOs = static_cast<uint8_t>(argc ? getIntArg(env, host) : 0);
    return makeString(env, takeRustString(uulan_mobile_combos(hostOs), "[]"));
}

napi_value napiStreamOptions(napi_env env, napi_callback_info) {
    return makeString(env, takeRustString(uulan_mobile_stream_options(), "{}"));
}

napi_value napiUpdateCheck(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3]{};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc != 3) return makeString(env, "{\"error\":\"缺少更新检查参数\"}");
    auto json = getStringArg(env, args[0]);
    auto channel = getStringArg(env, args[1]);
    auto current = getStringArg(env, args[2]);
    return makeString(env, takeRustString(uulan_mobile_update_check(json.c_str(), channel.c_str(), current.c_str())));
}

napi_value napiSendMouseRelative(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2]{};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc == 2) {
        SessionManager::instance().sendMouseRelative(
            static_cast<int32_t>(getIntArg(env, args[0])), static_cast<int32_t>(getIntArg(env, args[1])));
    }
    return makeUndefined(env);
}

napi_value napiCancelConnecting(napi_env env, napi_callback_info) {
    SessionManager::instance().cancelConnecting();
    return makeUndefined(env);
}

napi_value napiSetPrivacyMode(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value arg = nullptr;
    napi_get_cb_info(env, info, &argc, &arg, nullptr, nullptr);
    const auto mode = argc ? getIntArg(env, arg, -1) : -1;
    if (mode >= 0 && mode <= 2) SessionManager::instance().setPrivacyMode(static_cast<uint8_t>(mode));
    return makeUndefined(env);
}

napi_value napiSetPrivacyImage(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value arg = nullptr;
    napi_get_cb_info(env, info, &argc, &arg, nullptr, nullptr);
    napi_valuetype type = napi_undefined;
    if (argc) napi_typeof(env, arg, &type);
    void *data = nullptr;
    size_t len = 0;
    if (type != napi_null) {
        bool buffer = false;
        bool array = false;
        if (argc) {
            napi_is_arraybuffer(env, arg, &buffer);
            napi_is_typedarray(env, arg, &array);
        }
        if (buffer) {
            if (napi_get_arraybuffer_info(env, arg, &data, &len) != napi_ok) {
                return makeString(env, "无法读取图片数据");
            }
        } else if (array) {
            napi_typedarray_type element = napi_int8_array;
            if (napi_get_typedarray_info(env, arg, &element, &len, &data, nullptr, nullptr) != napi_ok ||
                element != napi_uint8_array) return makeString(env, "图片数据须为字节数组");
        }
        if (!data || !len) return makeString(env, "图片数据为空或格式错误");
    }
    char *error = uulan_set_privacy_image(static_cast<const uint8_t *>(data), len);
    if (error) return makeString(env, takeRustString(error));
    napi_value result = nullptr;
    napi_get_null(env, &result);
    return result;
}

napi_value napiHasPrivacyImage(napi_env env, napi_callback_info) {
    napi_value value = nullptr;
    napi_get_boolean(env, uulan_has_privacy_image(), &value);
    return value;
}

napi_value napiSyncPrivacyImage(napi_env env, napi_callback_info) {
    SessionManager::instance().syncPrivacyImage();
    return makeUndefined(env);
}

napi_value napiIsPaste(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value arg = nullptr;
    napi_get_cb_info(env, info, &argc, &arg, nullptr, nullptr);
    const auto code = argc ? getIntArg(env, arg, -1) : -1;
    const bool paste = code >= 0 && code <= UINT16_MAX &&
        SessionManager::instance().isPaste(static_cast<uint16_t>(code));
    napi_value value = nullptr;
    napi_get_boolean(env, paste, &value);
    return value;
}

using FileReply = std::variant<std::monostate, std::nullptr_t, bool, std::string>;

struct FileWork {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    std::function<FileReply()> execute;
    FileReply result;
};

napi_value queueFileWork(napi_env env, const char *name, std::function<FileReply()> execute,
                         bool fireAndForget = false) {
    auto work = std::make_unique<FileWork>();
    work->execute = std::move(execute);
    napi_value promise = nullptr;
    if (fireAndForget) {
        promise = makeUndefined(env);
    } else if (napi_create_promise(env, &work->deferred, &promise) != napi_ok) {
        return nullptr;
    }
    auto status = napi_create_async_work(env, nullptr, makeString(env, name),
        [](napi_env, void *data) {
            auto &request = *static_cast<FileWork *>(data);
            request.result = request.execute();
        },
        [](napi_env env, napi_status status, void *data) {
            std::unique_ptr<FileWork> request(static_cast<FileWork *>(data));
            if (!request->deferred) {
                napi_delete_async_work(env, request->work);
                return;
            }
            if (status != napi_ok) {
                rejectConnect(env, request->deferred, "文件操作已取消");
            } else {
                napi_value value = nullptr;
                if (const auto *success = std::get_if<bool>(&request->result)) {
                    napi_get_boolean(env, *success, &value);
                } else if (const auto *result = std::get_if<std::string>(&request->result)) {
                    value = makeString(env, *result);
                } else if (std::holds_alternative<std::nullptr_t>(request->result)) {
                    napi_get_null(env, &value);
                } else {
                    value = makeUndefined(env);
                }
                napi_resolve_deferred(env, request->deferred, value);
            }
            napi_delete_async_work(env, request->work);
        },
        work.get(), &work->work);
    if (status == napi_ok) status = napi_queue_async_work(env, work->work);
    if (status == napi_ok) {
        work.release();
    } else {
        if (work->deferred) rejectConnect(env, work->deferred, "无法提交文件操作");
        if (work->work) napi_delete_async_work(env, work->work);
    }
    return promise;
}

napi_value napiViewerFileConnect(napi_env env, napi_callback_info info) {
    size_t argc = 5;
    napi_value args[5]{};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    const auto viewer = argc >= 1 ? getIntArg(env, args[0]) : 0;
    const auto host = argc >= 2 ? getStringArg(env, args[1]) : "";
    const auto port = argc >= 3 ? getIntArg(env, args[2]) : 0;
    const auto token = argc >= 4 ? getIntArg(env, args[3]) : -1;
    const auto epoch = argc >= 5 ? getIntArg(env, args[4]) : 0;
    auto session = viewer > 0 && epoch > 0 ? SessionManager::instance().fileSession(viewer, epoch) : nullptr;
    return queueFileWork(env, "viewerFileConnect", [session, host, port, token]() -> FileReply {
        if (!session) return std::string("文件连接已取消");
        if (host.empty() || port < 1 || port > UINT16_MAX || token < 0 || token > UINT32_MAX ||
            static_cast<uint64_t>(token) != session->viewerId) return std::string("文件连接参数无效");
        auto error = SessionManager::instance().connectFiles(session, host, static_cast<uint16_t>(port),
                                                             static_cast<uint32_t>(token));
        if (!error.empty()) return error;
        return nullptr;
    });
}

std::shared_ptr<SessionHolder> getFileSession(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value arg = nullptr;
    napi_get_cb_info(env, info, &argc, &arg, nullptr, nullptr);
    const auto viewer = argc ? getIntArg(env, arg) : 0;
    return viewer > 0 ? SessionManager::instance().fileSession(viewer) : nullptr;
}

napi_value napiViewerFileClose(napi_env env, napi_callback_info info) {
    auto session = getFileSession(env, info);
    return queueFileWork(env, "viewerFileClose", [session]() -> FileReply {
        SessionManager::instance().closeFiles(session);
        return std::monostate{};
    });
}

napi_value napiFilePull(napi_env env, napi_callback_info) {
    auto session = SessionManager::instance().fileSession();
    return queueFileWork(env, "filePull", [session]() -> FileReply {
        if (session && session->active.load(std::memory_order_acquire)) uulan_net_file_pull(session->net);
        return std::monostate{};
    }, true);
}

napi_value napiFilesListDir(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3]{};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    auto session = argc ? SessionManager::instance().fileSession(getIntArg(env, args[0])) : nullptr;
    auto path = argc >= 2 ? getStringArg(env, args[1]) : "";
    bool hidden = argc >= 3 && getBoolArg(env, args[2]);
    return queueFileWork(env, "filesListDir", [session, path, hidden]() -> FileReply {
        auto &manager = SessionManager::instance();
        const std::string closed = "{\"error\":\"文件连接已断开\"}";
        if (!manager.isFileSession(session)) return closed;
        auto result = takeRustString(uulan_files_list_dir(session->viewerId, path.c_str(), hidden), closed.c_str());
        return manager.isFileSession(session) ? result : closed;
    });
}

napi_value napiFilesListClip(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2]{};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    auto session = argc ? SessionManager::instance().fileSession(getIntArg(env, args[0])) : nullptr;
    auto clip = argc >= 2 ? getIntArg(env, args[1], -1) : -1;
    return queueFileWork(env, "filesListClip", [session, clip]() -> FileReply {
        auto &manager = SessionManager::instance();
        const std::string closed = "{\"error\":\"文件连接已断开\"}";
        if (!manager.isFileSession(session)) return closed;
        if (clip < 0 || clip > UINT32_MAX) return std::string("{\"error\":\"剪贴板文件标识无效\"}");
        auto result = takeRustString(uulan_files_list_clip(session->viewerId, static_cast<uint32_t>(clip)), closed.c_str());
        return manager.isFileSession(session) ? result : closed;
    });
}

using FilePathsCommand = bool (*)(uint64_t, const char *);
using FileCancelCommand = bool (*)(uint64_t);

napi_value queuePathsCommand(napi_env env, napi_callback_info info, const char *name, FilePathsCommand command) {
    size_t argc = 2;
    napi_value args[2]{};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    auto session = argc == 2 ? SessionManager::instance().fileSession(getIntArg(env, args[0])) : nullptr;
    auto paths = argc == 2 ? getStringArg(env, args[1]) : "";
    return queueFileWork(env, name, [session, paths, command]() -> FileReply {
        return SessionManager::instance().runFileCommand(session, command, paths.c_str());
    });
}

napi_value napiFilesDownload(napi_env env, napi_callback_info info) {
    return queuePathsCommand(env, info, "filesDownload", uulan_files_download);
}

napi_value napiFilesSend(napi_env env, napi_callback_info info) {
    return queuePathsCommand(env, info, "filesSend", uulan_files_send);
}

napi_value queueCancelCommand(napi_env env, napi_callback_info info, const char *name, FileCancelCommand command) {
    auto session = getFileSession(env, info);
    return queueFileWork(env, name, [session, command]() -> FileReply {
        return SessionManager::instance().runFileCommand(session, command);
    });
}

napi_value napiFilesCancelSend(napi_env env, napi_callback_info info) {
    return queueCancelCommand(env, info, "filesCancelSend", uulan_files_cancel_send);
}

napi_value napiFilesCancelRecv(napi_env env, napi_callback_info info) {
    return queueCancelCommand(env, info, "filesCancelRecv", uulan_files_cancel_recv);
}

napi_value napiFilesCancelAll(napi_env env, napi_callback_info info) {
    return queueCancelCommand(env, info, "filesCancelAll", uulan_files_cancel_all);
}

napi_value napiFilesTransferStatus(napi_env env, napi_callback_info info) {
    auto session = getFileSession(env, info);
    return queueFileWork(env, "filesTransferStatus", [session]() -> FileReply {
        auto &manager = SessionManager::instance();
        if (!manager.isFileSession(session)) return std::string("[]");
        auto result = takeRustString(uulan_files_transfer_status(session->viewerId), "[]");
        return manager.isFileSession(session) ? result : "[]";
    });
}

void cleanupEventCallback(void *data) {
    SessionManager::instance().setEventCallback(static_cast<napi_env>(data), nullptr);
}

// ---- 模块初始化：同时绑定 XComponent 与 N-API 接口 ----

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"init", nullptr, napiInit, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"discover", nullptr, napiDiscover, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"configLoad", nullptr, napiConfigLoad, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"configSave", nullptr, napiConfigSave, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"buildParams", nullptr, napiBuildParams, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"connect", nullptr, napiConnect, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"disconnect", nullptr, napiDisconnect, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"getSessionState", nullptr, napiGetSessionState, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendMouseMove", nullptr, napiSendMouseMove, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendMouseButton", nullptr, napiSendMouseButton, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendScroll", nullptr, napiSendScroll, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendKey", nullptr, napiSendKey, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendClipboard", nullptr, napiSendClipboard, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"releaseAll", nullptr, napiReleaseAll, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setVisible", nullptr, napiSetVisible, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setViewport", nullptr, napiSetViewport, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"requestKeyframe", nullptr, napiRequestKeyframe, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setEventCallback", nullptr, napiSetEventCallback, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setPlacement", nullptr, napiSetPlacement, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setCursorState", nullptr, napiSetCursorState, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"queryCodecs", nullptr, napiQueryCodecs, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"combos", nullptr, napiCombos, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"streamOptions", nullptr, napiStreamOptions, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"updateCheck", nullptr, napiUpdateCheck, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendMouseRelative", nullptr, napiSendMouseRelative, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"cancelConnecting", nullptr, napiCancelConnecting, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setPrivacyMode", nullptr, napiSetPrivacyMode, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setPrivacyImage", nullptr, napiSetPrivacyImage, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"hasPrivacyImage", nullptr, napiHasPrivacyImage, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"syncPrivacyImage", nullptr, napiSyncPrivacyImage, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"isPaste", nullptr, napiIsPaste, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"viewerFileConnect", nullptr, napiViewerFileConnect, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"viewerFileClose", nullptr, napiViewerFileClose, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"filePull", nullptr, napiFilePull, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"filesListDir", nullptr, napiFilesListDir, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"filesDownload", nullptr, napiFilesDownload, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"filesSend", nullptr, napiFilesSend, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"filesListClip", nullptr, napiFilesListClip, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"filesCancelSend", nullptr, napiFilesCancelSend, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"filesCancelRecv", nullptr, napiFilesCancelRecv, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"filesCancelAll", nullptr, napiFilesCancelAll, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"filesTransferStatus", nullptr, napiFilesTransferStatus, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    napi_add_env_cleanup_hook(env, cleanupEventCallback, env);

    // 若由 ArkUI XComponent(libraryname: 'uulan_ohos') 加载，注册原生 Surface 回调
    napi_value exportInstance = nullptr;
    if (napi_get_named_property(env, exports, OH_NATIVE_XCOMPONENT_OBJ, &exportInstance) == napi_ok &&
        exportInstance != nullptr) {
        OH_NativeXComponent *nativeXComponent = nullptr;
        if (napi_unwrap(env, exportInstance, reinterpret_cast<void **>(&nativeXComponent)) == napi_ok &&
            nativeXComponent != nullptr) {
            OH_NativeXComponent_RegisterCallback(nativeXComponent, &g_xcomponentCb);
            OH_LOG_INFO(LOG_APP, "OH_NativeXComponent callback registered");
        }
    }

    return exports;
}
EXTERN_C_END

static napi_module uulanModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "uulan_ohos",
    .nm_priv = nullptr,
    .reserved = {0},
};

extern "C" __attribute__((constructor)) void RegisterUulanOhosModule(void) {
    napi_module_register(&uulanModule);
}

} // namespace
