#include "gl_renderer.h"

#include <algorithm>
#include <array>
#include <cmath>

#include <EGL/egl.h>
#include <GLES3/gl3.h>
#include <GLES2/gl2ext.h>
#include <hilog/log.h>
#include <native_image/native_image.h>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x3200
#define LOG_TAG "UulanGL"

namespace {
constexpr char kVertex3[] = R"(#version 300 es
layout(location = 0) in vec2 position;
layout(location = 1) in vec2 texCoord;
uniform mat4 texMatrix;
out vec2 uv;
void main() {
    gl_Position = vec4(position, 0.0, 1.0);
    uv = (texMatrix * vec4(texCoord, 0.0, 1.0)).xy;
})";

constexpr char kVideo3[] = R"(#version 300 es
#extension GL_OES_EGL_image_external_essl3 : require
precision mediump float;
uniform samplerExternalOES picture;
in vec2 uv;
out vec4 color;
void main() { color = texture(picture, uv); })";

constexpr char kVertex2[] = R"(
attribute vec2 position;
attribute vec2 texCoord;
uniform mat4 texMatrix;
varying vec2 uv;
void main() {
    gl_Position = vec4(position, 0.0, 1.0);
    uv = (texMatrix * vec4(texCoord, 0.0, 1.0)).xy;
})";

constexpr char kVideo2[] = R"(
#extension GL_OES_EGL_image_external : require
precision mediump float;
uniform samplerExternalOES picture;
varying vec2 uv;
void main() { gl_FragColor = texture2D(picture, uv); })";

constexpr char kCursor3[] = R"(#version 300 es
precision mediump float;
uniform sampler2D picture;
in vec2 uv;
out vec4 color;
void main() { color = texture(picture, uv); })";

constexpr std::array<GLfloat, 16> kIdentity = {
    1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1
};
constexpr std::array<GLfloat, 16> kFlipY = {
    1, 0, 0, 0, 0, -1, 0, 0, 0, 0, 1, 0, 0, 1, 0, 1
};

GLuint compileShader(GLenum type, const char *source) {
    GLuint shader = glCreateShader(type);
    glShaderSource(shader, 1, &source, nullptr);
    glCompileShader(shader);
    GLint ok = GL_FALSE;
    glGetShaderiv(shader, GL_COMPILE_STATUS, &ok);
    if (ok == GL_TRUE) return shader;
    char log[256]{};
    glGetShaderInfoLog(shader, sizeof(log), nullptr, log);
    OH_LOG_WARN(LOG_APP, "着色器编译失败：%{public}s", log);
    glDeleteShader(shader);
    return 0;
}

GLuint createProgram(const char *vertex, const char *fragment) {
    GLuint vs = compileShader(GL_VERTEX_SHADER, vertex);
    GLuint fs = compileShader(GL_FRAGMENT_SHADER, fragment);
    GLuint program = 0;
    if (vs && fs) {
        program = glCreateProgram();
        glAttachShader(program, vs);
        glAttachShader(program, fs);
        glBindAttribLocation(program, 0, "position");
        glBindAttribLocation(program, 1, "texCoord");
        glLinkProgram(program);
        GLint ok = GL_FALSE;
        glGetProgramiv(program, GL_LINK_STATUS, &ok);
        if (ok != GL_TRUE) {
            char log[256]{};
            glGetProgramInfoLog(program, sizeof(log), nullptr, log);
            OH_LOG_WARN(LOG_APP, "着色器链接失败：%{public}s", log);
            glDeleteProgram(program);
            program = 0;
        }
    }
    glDeleteShader(vs);
    glDeleteShader(fs);
    return program;
}

GLuint createTexture(GLenum target) {
    GLuint texture = 0;
    glGenTextures(1, &texture);
    glBindTexture(target, texture);
    glTexParameteri(target, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(target, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(target, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(target, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    return texture;
}

void drawQuad(GLuint program, GLuint vbo, GLint matrixLocation, const GLfloat *matrix,
              float left, float top, float width, float height) {
    float x0 = 2 * left - 1;
    float x1 = 2 * (left + width) - 1;
    float y0 = 1 - 2 * top;
    float y1 = 1 - 2 * (top + height);
    GLfloat vertices[] = {
        x0, y1, 0, 0, x1, y1, 1, 0,
        x0, y0, 0, 1, x1, y0, 1, 1,
    };
    glUseProgram(program);
    glUniformMatrix4fv(matrixLocation, 1, GL_FALSE, matrix);
    glBindBuffer(GL_ARRAY_BUFFER, vbo);
    glBufferData(GL_ARRAY_BUFFER, sizeof(vertices), vertices, GL_STREAM_DRAW);
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 4 * sizeof(GLfloat), nullptr);
    glVertexAttribPointer(1, 2, GL_FLOAT, GL_FALSE, 4 * sizeof(GLfloat),
                          reinterpret_cast<const void *>(2 * sizeof(GLfloat)));
    glEnableVertexAttribArray(0);
    glEnableVertexAttribArray(1);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
}

constexpr int kArrowW = 12;
constexpr int kArrowH = 17;

std::array<uint8_t, kArrowW * kArrowH * 4> arrowPixels() {
    constexpr const char *rows[] = {
        "B", "BB", "BWB", "BWWB", "BWWWB", "BWWWWB", "BWWWWWB",
        "BWWWWWWB", "BWWWWWWWB", "BWWWWWWWWB", "BWWWWBBBBBB",
        "BWWBWWB", "BWB BWWB", "BB  BWWB", "B    BWWB", "     BWWB", "      BB",
    };
    std::array<uint8_t, kArrowW * kArrowH * 4> rgba{};
    for (int y = 0; y < kArrowH; ++y) {
        for (int x = 0; rows[y][x] != '\0'; ++x) {
            char c = rows[y][x];
            if (c == ' ') continue;
            size_t offset = (y * kArrowW + x) * 4;
            rgba[offset] = rgba[offset + 1] = rgba[offset + 2] = c == 'W' ? 255 : 0;
            rgba[offset + 3] = 255;
        }
    }
    return rgba;
}

struct EglState {
    EGLDisplay display = EGL_NO_DISPLAY;
    EGLConfig config = nullptr;
    EGLContext context = EGL_NO_CONTEXT;
    EGLSurface idle = EGL_NO_SURFACE;
    EGLSurface window = EGL_NO_SURFACE;

    bool init() {
        display = eglGetDisplay(EGL_DEFAULT_DISPLAY);
        if (display == EGL_NO_DISPLAY || !eglInitialize(display, nullptr, nullptr) ||
            !eglBindAPI(EGL_OPENGL_ES_API)) return false;
        constexpr EGLint configAttrs[] = {
            EGL_SURFACE_TYPE, EGL_WINDOW_BIT | EGL_PBUFFER_BIT, EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
            EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8, EGL_NONE,
        };
        EGLint count = 0;
        if (!eglChooseConfig(display, configAttrs, &config, 1, &count) || count == 0) return false;
        constexpr EGLint contextAttrs[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
        context = eglCreateContext(display, config, EGL_NO_CONTEXT, contextAttrs);
        if (context == EGL_NO_CONTEXT) return false;
        constexpr EGLint idleAttrs[] = {EGL_WIDTH, 1, EGL_HEIGHT, 1, EGL_NONE};
        idle = eglCreatePbufferSurface(display, config, idleAttrs);
        return idle != EGL_NO_SURFACE && eglMakeCurrent(display, idle, idle, context);
    }

    void detach() {
        if (window == EGL_NO_SURFACE) return;
        if (!eglMakeCurrent(display, idle, idle, context)) {
            eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        }
        eglDestroySurface(display, window);
        window = EGL_NO_SURFACE;
    }

    void attach(OHNativeWindow *win) {
        window = eglCreateWindowSurface(display, config, reinterpret_cast<EGLNativeWindowType>(win), nullptr);
        if (window == EGL_NO_SURFACE || !eglMakeCurrent(display, window, window, context)) {
            OH_LOG_ERROR(LOG_APP, "绑定 EGL 窗口失败：%{public}x", eglGetError());
            detach();
            return;
        }
        eglSwapInterval(display, 0);
        OH_LOG_INFO(LOG_APP, "EGL 窗口绑定成功");
    }

    ~EglState() {
        if (display == EGL_NO_DISPLAY) return;
        detach();
        eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        if (idle != EGL_NO_SURFACE) eglDestroySurface(display, idle);
        if (context != EGL_NO_CONTEXT) eglDestroyContext(display, context);
        eglTerminate(display);
        eglReleaseThread();
    }
};
}

GlRenderer::GlRenderer() : thread_(&GlRenderer::renderLoop, this) {}

GlRenderer::~GlRenderer() {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        stopping_ = true;
    }
    cv_.notify_all();
    thread_.join();
}

OHNativeWindow *GlRenderer::inputWindow() {
    std::unique_lock<std::mutex> lock(mutex_);
    cv_.wait(lock, [this] { return ready_; });
    return inputWindow_;
}

void GlRenderer::attachWindow(OHNativeWindow *win, int w, int h) {
    if (!win || OH_NativeWindow_NativeObjectReference(win) != 0) return;
    std::shared_ptr<OHNativeWindow> retained(win, [](OHNativeWindow *ptr) {
        OH_NativeWindow_NativeObjectUnreference(ptr);
    });
    {
        std::lock_guard<std::mutex> lock(mutex_);
        targetWindow_ = std::move(retained);
        windowW_ = w;
        windowH_ = h;
        ++windowRevision_;
    }
    cv_.notify_all();
}

void GlRenderer::resizeWindow(int w, int h, OHNativeWindow *win) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (win && targetWindow_.get() != win) return;
    windowW_ = w;
    windowH_ = h;
    dirty_ = true;
    cv_.notify_all();
}

void GlRenderer::detachWindowSync(OHNativeWindow *win) {
    std::unique_lock<std::mutex> lock(mutex_);
    if (win && targetWindow_.get() != win) {
        const uint64_t revision = windowRevision_;
        cv_.wait(lock, [this, revision] { return appliedRevision_ >= revision; });
        return;
    }
    targetWindow_.reset();
    const uint64_t revision = ++windowRevision_;
    cv_.notify_all();
    cv_.wait(lock, [this, revision] { return appliedRevision_ >= revision; });
}

void GlRenderer::setPlacement(float left, float top, float width, float height) {
    if (!std::isfinite(left) || !std::isfinite(top) || !std::isfinite(width) ||
        !std::isfinite(height) || width <= 0 || height <= 0) return;
    std::lock_guard<std::mutex> lock(mutex_);
    placement_ = {left, top, width, height};
    dirty_ = true;
    cv_.notify_all();
}

void GlRenderer::setSourceSize(int width, int height) {
    if (width <= 0 || height <= 0) return;
    std::lock_guard<std::mutex> lock(mutex_);
    if (sourceW_ == width) return;
    sourceW_ = width;
    dirty_ = true;
    cv_.notify_all();
}

void GlRenderer::setCursorShape(uint32_t id, int hotX, int hotY, int w, int h, const uint8_t *bgra, size_t len) {
    if (!bgra || w <= 0 || h <= 0 || static_cast<size_t>(w) > len / 4 / static_cast<size_t>(h)) return;
    auto cursor = std::make_shared<Cursor>();
    cursor->hotX = hotX;
    cursor->hotY = hotY;
    cursor->width = w;
    cursor->height = h;
    cursor->rgba.resize(static_cast<size_t>(w) * h * 4);
    for (size_t i = 0; i < cursor->rgba.size(); i += 4) {
        cursor->rgba[i] = bgra[i + 2];
        cursor->rgba[i + 1] = bgra[i + 1];
        cursor->rgba[i + 2] = bgra[i];
        cursor->rgba[i + 3] = bgra[i + 3];
    }
    std::lock_guard<std::mutex> lock(mutex_);
    cursors_[id] = std::move(cursor);
    if (!cursorId_) cursorId_ = id;
    if (cursorId_ == id) {
        dirty_ = true;
        cv_.notify_all();
    }
}

void GlRenderer::setCursorId(uint32_t id) {
    std::lock_guard<std::mutex> lock(mutex_);
    cursorId_ = id;
    dirty_ = true;
    cv_.notify_all();
}

void GlRenderer::setCursorState(float normX, float normY, bool visible) {
    if (!std::isfinite(normX) || !std::isfinite(normY)) return;
    std::lock_guard<std::mutex> lock(mutex_);
    cursorX_ = std::clamp(normX, 0.f, 1.f);
    cursorY_ = std::clamp(normY, 0.f, 1.f);
    cursorVisible_ = visible;
    dirty_ = true;
    cv_.notify_all();
}

void GlRenderer::clearCursors() {
    std::lock_guard<std::mutex> lock(mutex_);
    cursors_.clear();
    cursorId_.reset();
    cursorVisible_ = false;
    dirty_ = true;
    cv_.notify_all();
}

void GlRenderer::resetFrame() {
    std::unique_lock<std::mutex> lock(mutex_);
    const uint64_t revision = ++frameRevision_;
    placement_ = {};
    cv_.notify_all();
    cv_.wait(lock, [this, revision] { return appliedFrameRevision_ >= revision; });
}

void GlRenderer::onFrameAvailable(void *context) {
    auto &self = *static_cast<GlRenderer *>(context);
    std::lock_guard<std::mutex> lock(self.mutex_);
    self.frameAvailable_ = true;
    self.cv_.notify_all();
}

void GlRenderer::renderLoop() {
    EglState egl;
    const bool hasGl = egl.init();
    GLuint video = 0, overlay = 0, external = 0, cursorTexture = 0, vbo = 0;
    GLint videoMatrix = -1, cursorMatrix = -1;
    OH_NativeImage *image = nullptr;
    OHNativeWindow *input = nullptr;
    if (hasGl) {
        video = createProgram(kVertex3, kVideo3);
        if (!video) video = createProgram(kVertex2, kVideo2);
        overlay = createProgram(kVertex3, kCursor3);
        if (video) videoMatrix = glGetUniformLocation(video, "texMatrix");
        if (overlay) cursorMatrix = glGetUniformLocation(overlay, "texMatrix");
        glGenBuffers(1, &vbo);
        cursorTexture = createTexture(GL_TEXTURE_2D);
        if (video) {
            external = createTexture(GL_TEXTURE_EXTERNAL_OES);
            image = OH_NativeImage_Create(external, GL_TEXTURE_EXTERNAL_OES);
            if (image) {
                OH_NativeImage_SetDropBufferMode(image, true);
                OH_OnFrameAvailableListener listener{this, &GlRenderer::onFrameAvailable};
                if (OH_NativeImage_SetOnFrameAvailableListener(image, listener) == 0) {
                    input = OH_NativeImage_AcquireNativeWindow(image);
                }
            }
        }
    }
    if (!input) OH_LOG_ERROR(LOG_APP, "初始化视频渲染失败：%{public}x", eglGetError());
    {
        std::lock_guard<std::mutex> lock(mutex_);
        inputWindow_ = input;
        ready_ = true;
    }
    cv_.notify_all();

    auto matrix = kIdentity;
    bool hasFrame = false;
    bool unpresented = false;
    uint64_t revision = 0;
    uint64_t frameRevision = 0;
    int syncedW = 0;
    int syncedH = 0;
    std::shared_ptr<OHNativeWindow> activeWindow;
    std::shared_ptr<const Cursor> uploaded;
    bool textureReady = false;
    const auto arrow = arrowPixels();
    for (;;) {
        std::unique_lock<std::mutex> lock(mutex_);
        cv_.wait(lock, [&] {
            return stopping_ || frameAvailable_ || dirty_ || windowRevision_ != revision ||
                   frameRevision_ != frameRevision;
        });
        if (stopping_) break;
        bool frameAvailable = frameAvailable_;
        uint64_t targetFrameRevision = frameRevision_;
        bool reset = frameRevision != targetFrameRevision;
        frameAvailable_ = dirty_ = false;
        auto target = targetWindow_;
        uint64_t targetRevision = windowRevision_;
        int w = windowW_, h = windowH_, sourceW = sourceW_;
        Rect placement = placement_;
        float cursorX = cursorX_, cursorY = cursorY_;
        bool visible = cursorVisible_;
        std::shared_ptr<const Cursor> cursor;
        if (cursorId_) {
            auto found = cursors_.find(*cursorId_);
            if (found != cursors_.end()) cursor = found->second;
        }
        lock.unlock();

        if (revision != targetRevision) {
            if (activeWindow != target || egl.window == EGL_NO_SURFACE) {
                egl.detach();
                activeWindow.reset();
                if (hasGl && target) {
                    egl.attach(target.get());
                    if (egl.window != EGL_NO_SURFACE) activeWindow = std::move(target);
                }
                syncedW = syncedH = 0;
            }
            revision = targetRevision;
            {
                std::lock_guard<std::mutex> guard(mutex_);
                appliedRevision_ = revision;
            }
            cv_.notify_all();
        }
        if (reset) {
            hasFrame = unpresented = false;
            renderedFrames_.store(0, std::memory_order_relaxed);
        }
        if (frameAvailable && image && OH_NativeImage_UpdateSurfaceImage(image) == 0 &&
            OH_NativeImage_GetTransformMatrixV2(image, matrix.data()) == 0 && !reset) {
            hasFrame = unpresented = true;
        }
        if (reset) {
            frameRevision = targetFrameRevision;
            {
                std::lock_guard<std::mutex> guard(mutex_);
                appliedFrameRevision_ = frameRevision;
            }
            cv_.notify_all();
        }
        if (egl.window == EGL_NO_SURFACE) continue;
        EGLint surfW = 0, surfH = 0;
        eglQuerySurface(egl.display, egl.window, EGL_WIDTH, &surfW);
        eglQuerySurface(egl.display, egl.window, EGL_HEIGHT, &surfH);
        if (w > 0 && h > 0 && (syncedW != w || syncedH != h) && activeWindow) {
            syncedW = w;
            syncedH = h;
            if (surfW != w || surfH != h) {
                OH_NativeWindow_NativeWindowHandleOpt(activeWindow.get(), SET_BUFFER_GEOMETRY, w, h);
                eglQuerySurface(egl.display, egl.window, EGL_WIDTH, &surfW);
                eglQuerySurface(egl.display, egl.window, EGL_HEIGHT, &surfH);
                if (surfW != w || surfH != h) {
                    egl.detach();
                    egl.attach(activeWindow.get());
                    if (egl.window == EGL_NO_SURFACE) continue;
                    eglQuerySurface(egl.display, egl.window, EGL_WIDTH, &surfW);
                    eglQuerySurface(egl.display, egl.window, EGL_HEIGHT, &surfH);
                }
            }
            OH_LOG_INFO(LOG_APP, "EGL 缓冲尺寸同步: surface=%{public}dx%{public}d target=%{public}dx%{public}d",
                        surfW, surfH, w, h);
        }
        int drawW = surfW > 0 ? surfW : w;
        int drawH = surfH > 0 ? surfH : h;
        if (drawW <= 0 || drawH <= 0) continue;
        w = drawW;
        h = drawH;
        glViewport(0, 0, w, h);
        glClearColor(0.f, 0.f, 0.f, 1.f);
        glClear(GL_COLOR_BUFFER_BIT);
        if (hasFrame) {
            glBindTexture(GL_TEXTURE_EXTERNAL_OES, external);
            drawQuad(video, vbo, videoMatrix, matrix.data(),
                     placement.left, placement.top, placement.width, placement.height);
        }
        if (visible && overlay) {
            int cw = cursor ? cursor->width : kArrowW;
            int ch = cursor ? cursor->height : kArrowH;
            int hotX = cursor ? cursor->hotX : 0;
            int hotY = cursor ? cursor->hotY : 0;
            float cursorScale = std::clamp(std::min(w, h) / 420.f, 1.f, 3.5f);
            if (cursor) {
                float maxSide = std::max(cw, ch);
                float natural = sourceW > 0 ? placement.width * w / sourceW : cursorScale;
                cursorScale = std::clamp(natural, 14.f * cursorScale / maxSide, 22.f * cursorScale / maxSide);
            }
            glBindTexture(GL_TEXTURE_2D, cursorTexture);
            if (!textureReady || cursor != uploaded) {
                glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, cw, ch, 0, GL_RGBA, GL_UNSIGNED_BYTE,
                             cursor ? cursor->rgba.data() : arrow.data());
                uploaded = cursor;
                textureReady = true;
            }
            glEnable(GL_BLEND);
            glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
            drawQuad(overlay, vbo, cursorMatrix, kFlipY.data(),
                     placement.left + cursorX * placement.width - hotX * cursorScale / w,
                     placement.top + cursorY * placement.height - hotY * cursorScale / h,
                     cw * cursorScale / w, ch * cursorScale / h);
            glDisable(GL_BLEND);
        }
        if (eglSwapBuffers(egl.display, egl.window) && unpresented) {
            renderedFrames_.fetch_add(1, std::memory_order_relaxed);
            unpresented = false;
        }
    }
    egl.detach();
    if (image) {
        OH_NativeImage_UnsetOnFrameAvailableListener(image);
        OH_NativeImage_Destroy(&image);
    }
    if (hasGl) {
        glDeleteTextures(1, &external);
        glDeleteTextures(1, &cursorTexture);
        glDeleteBuffers(1, &vbo);
        glDeleteProgram(video);
        glDeleteProgram(overlay);
    }
}
