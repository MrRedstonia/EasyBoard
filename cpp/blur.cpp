// Two things the window asks the system for:
//
// "Blur behind the window": lets a theme draw the window see-through with the system blurring what is
// behind it (<window blur="true"> in theme.xml, see Main.qml). The app can't read what is behind its own
// window, and doesn't need to: the system does the blur, and where it can't, the theme's own opaque
// background is used instead (easyboard_window_blur() returns false).
//
//   Linux (Wayland)   the ext-background-effect-v1 protocol (KDE Plasma and others)
//
// "A shadow around the window": a window without a system title bar gets none unless it asks for one.
//
//   Linux (Wayland)   KDE's org_kde_kwin_shadow protocol: the shadow is drawn once into 8 small pictures
//                     that KWin stretches around the window
//
// "The system's window menu", opened by the title bar's right click and icon click: easyboard_window_menu().
//
//   Linux (Wayland)   xdg_toplevel.show_window_menu, which needs the serial of the last click, so a pointer
//                     of our own listens for clicks
//
// The Wayland part talks to libwayland-client directly, loaded at run time: no extra library to build
// against or to ship, and nothing happens when it is not there.

#include <QGuiApplication>
#include <QImage>
#include <QPainter>
#include <QPointer>
#include <QQuickWindow>
#include <QWindow>
#include <qpa/qplatformnativeinterface.h>
#include <algorithm>
#include <cmath>
#include <cstdint>

#if defined(Q_OS_LINUX)
#include <QLibrary>
#include <sys/mman.h>
#include <cstring>
#include <unistd.h>
#include <vector>

namespace {

// ---- the little of libwayland-client that is needed (the layout of these two structs is part of its ABI)
struct WlInterface;
struct WlMessage {
    const char *name;
    const char *signature;
    const WlInterface *const *types;
};
struct WlInterface {
    const char *name;
    int version;
    int methodCount;
    const WlMessage *methods;
    int eventCount;
    const WlMessage *events;
};
struct WlProxy;
struct WlDisplay;
struct WlQueue;

// ---- ext_background_effect_v1 (what wayland-scanner makes of ext-background-effect-v1.xml)
const WlInterface *g_wlSurfaceInterface = nullptr;    // from libwayland-client (filled in by load())
const WlInterface *g_wlRegionInterface = nullptr;
const WlInterface *g_wlRegistryInterface = nullptr;

const WlInterface *g_effectTypes[4] = {nullptr, nullptr, nullptr, nullptr};   // see load()
const WlMessage kManagerRequests[] = {
    {"destroy", "", g_effectTypes + 0},
    {"get_background_effect", "no", g_effectTypes + 1},
};
const WlMessage kManagerEvents[] = {{"capabilities", "u", g_effectTypes + 0}};
const WlInterface kManagerInterface = {"ext_background_effect_manager_v1", 1, 2, kManagerRequests, 1, kManagerEvents};
const WlMessage kEffectSurfaceRequests[] = {
    {"destroy", "", g_effectTypes + 0},
    {"set_blur_region", "?o", g_effectTypes + 3},
};
const WlInterface kEffectSurfaceInterface = {"ext_background_effect_surface_v1", 1, 2, kEffectSurfaceRequests, 0, nullptr};

// ---- org_kde_kwin_shadow_manager / org_kde_kwin_shadow, and wl_shm for the pictures
const WlInterface *g_wlBufferInterface = nullptr;
const WlInterface *g_wlShmInterface = nullptr;
const WlInterface *g_wlShmPoolInterface = nullptr;
const WlInterface *g_wlSeatInterface = nullptr;
const WlInterface *g_wlPointerInterface = nullptr;
const WlInterface *g_shadowTypes[3] = {nullptr, nullptr, nullptr};
const WlMessage kShadowManagerRequests[] = {
    {"create", "no", g_shadowTypes + 0},
    {"unset", "o", g_shadowTypes + 1},
    {"destroy", "", g_shadowTypes + 0},
};
const WlInterface kShadowManagerInterface = {"org_kde_kwin_shadow_manager", 2, 3, kShadowManagerRequests, 0, nullptr};
const WlMessage kShadowRequests[] = {
    {"commit", "", g_shadowTypes + 0},
    {"attach_left", "o", g_shadowTypes + 2},
    {"attach_top_left", "o", g_shadowTypes + 2},
    {"attach_top", "o", g_shadowTypes + 2},
    {"attach_top_right", "o", g_shadowTypes + 2},
    {"attach_right", "o", g_shadowTypes + 2},
    {"attach_bottom_right", "o", g_shadowTypes + 2},
    {"attach_bottom", "o", g_shadowTypes + 2},
    {"attach_bottom_left", "o", g_shadowTypes + 2},
    {"set_left_offset", "f", g_shadowTypes + 0},
    {"set_top_offset", "f", g_shadowTypes + 0},
    {"set_right_offset", "f", g_shadowTypes + 0},
    {"set_bottom_offset", "f", g_shadowTypes + 0},
    {"destroy", "", g_shadowTypes + 0},
};
const WlInterface kShadowInterface = {"org_kde_kwin_shadow", 2, 14, kShadowRequests, 0, nullptr};

struct Wayland {
    bool tried = false;
    bool ok = false;
    QLibrary lib;
    WlDisplay *display = nullptr;
    WlQueue *queue = nullptr;
    WlProxy *registry = nullptr;
    WlProxy *compositor = nullptr;      // Qt's own
    WlProxy *manager = nullptr;
    WlProxy *shadowManager = nullptr;
    WlProxy *shm = nullptr;
    WlProxy *seat = nullptr;
    WlProxy *pointer = nullptr;
    uint32_t seatCapabilities = 0;
    uint32_t pointerSerial = 0;
    bool canBlur = false;
    // what is applied to which window
    QPointer<QWindow> window;
    void *surface = nullptr;
    WlProxy *effect = nullptr;
    int radius = 0;
    QMetaObject::Connection sizeWatch[2];
    QPointer<QWindow> shadowWindow;
    void *shadowSurface = nullptr;
    WlProxy *shadow = nullptr;
    std::vector<WlProxy *> shadowBuffers;
    int shadowRadius = -1;

    // libwayland-client
    WlProxy *(*marshalFlags)(WlProxy *, uint32_t, const WlInterface *, uint32_t, uint32_t, ...) = nullptr;
    int (*addListener)(WlProxy *, void (**)(void), void *) = nullptr;
    uint32_t (*getVersion)(WlProxy *) = nullptr;
    void *(*createWrapper)(void *) = nullptr;
    void (*destroyWrapper)(void *) = nullptr;
    void (*setQueue)(WlProxy *, WlQueue *) = nullptr;
    WlQueue *(*createQueue)(WlDisplay *) = nullptr;
    int (*roundtrip)(WlDisplay *, WlQueue *) = nullptr;
    int (*flush)(WlDisplay *) = nullptr;
    int (*dispatchPending)(WlDisplay *, WlQueue *) = nullptr;
} g;

constexpr uint32_t kDestroyFlag = 1;   // WL_MARSHAL_FLAG_DESTROY

void onGlobal(void *, WlProxy *registry, uint32_t name, const char *iface, uint32_t version) {
    Q_UNUSED(version)
    if (qstrcmp(iface, "ext_background_effect_manager_v1") == 0 && !g.manager)
        g.manager = g.marshalFlags(registry, 0, &kManagerInterface, 1, 0, name, kManagerInterface.name, 1u, static_cast<void *>(nullptr));
    else if (qstrcmp(iface, "org_kde_kwin_shadow_manager") == 0 && !g.shadowManager) {
        const uint32_t v = std::min<uint32_t>(version, 2);
        g.shadowManager = g.marshalFlags(registry, 0, &kShadowManagerInterface, v, 0, name, kShadowManagerInterface.name, v, static_cast<void *>(nullptr));
    }
    else if (qstrcmp(iface, "wl_seat") == 0 && !g.seat && g_wlSeatInterface)
        g.seat = g.marshalFlags(registry, 0, g_wlSeatInterface, 1, 0, name, g_wlSeatInterface->name, 1u, static_cast<void *>(nullptr));
    else if (qstrcmp(iface, "wl_shm") == 0 && !g.shm && g_wlShmInterface)
        g.shm = g.marshalFlags(registry, 0, g_wlShmInterface, 1, 0, name, g_wlShmInterface->name, 1u, static_cast<void *>(nullptr));
}
void onGlobalRemove(void *, WlProxy *, uint32_t) {}
void onSeatCapabilities(void *, WlProxy *, uint32_t caps) { g.seatCapabilities = caps; }
void onPointerButton(void *, WlProxy *, uint32_t serial, uint32_t, uint32_t, uint32_t) { g.pointerSerial = serial; }
void onPointerIgnored(void *, WlProxy *) {}
void onCapabilities(void *, WlProxy *, uint32_t flags) {
    g.canBlur = (flags & 1) != 0;
}

bool load() {
    if (g.tried)
        return g.ok;
    g.tried = true;
    if (!QGuiApplication::platformName().startsWith(QLatin1String("wayland")))
        return false;
    auto *ni = QGuiApplication::platformNativeInterface();
    if (!ni)
        return false;
    g.display = static_cast<WlDisplay *>(ni->nativeResourceForIntegration("wl_display"));
    g.compositor = static_cast<WlProxy *>(ni->nativeResourceForIntegration("compositor"));
    if (!g.display || !g.compositor)
        return false;

    g.lib.setFileNameAndVersion(QStringLiteral("wayland-client"), 0);
    if (!g.lib.load())
        return false;
    auto sym = [](const char *n) { return g.lib.resolve(n); };
    g.marshalFlags = reinterpret_cast<decltype(g.marshalFlags)>(sym("wl_proxy_marshal_flags"));
    g.addListener = reinterpret_cast<decltype(g.addListener)>(sym("wl_proxy_add_listener"));
    g.getVersion = reinterpret_cast<decltype(g.getVersion)>(sym("wl_proxy_get_version"));
    g.createWrapper = reinterpret_cast<decltype(g.createWrapper)>(sym("wl_proxy_create_wrapper"));
    g.destroyWrapper = reinterpret_cast<decltype(g.destroyWrapper)>(sym("wl_proxy_wrapper_destroy"));
    g.setQueue = reinterpret_cast<decltype(g.setQueue)>(sym("wl_proxy_set_queue"));
    g.createQueue = reinterpret_cast<decltype(g.createQueue)>(sym("wl_display_create_queue"));
    g.roundtrip = reinterpret_cast<decltype(g.roundtrip)>(sym("wl_display_roundtrip_queue"));
    g.flush = reinterpret_cast<decltype(g.flush)>(sym("wl_display_flush"));
    g.dispatchPending = reinterpret_cast<decltype(g.dispatchPending)>(sym("wl_display_dispatch_queue_pending"));
    g_wlSeatInterface = reinterpret_cast<const WlInterface *>(sym("wl_seat_interface"));
    g_wlPointerInterface = reinterpret_cast<const WlInterface *>(sym("wl_pointer_interface"));
    g_wlSurfaceInterface = reinterpret_cast<const WlInterface *>(sym("wl_surface_interface"));
    g_wlRegionInterface = reinterpret_cast<const WlInterface *>(sym("wl_region_interface"));
    g_wlRegistryInterface = reinterpret_cast<const WlInterface *>(sym("wl_registry_interface"));
    g_wlBufferInterface = reinterpret_cast<const WlInterface *>(sym("wl_buffer_interface"));
    g_wlShmInterface = reinterpret_cast<const WlInterface *>(sym("wl_shm_interface"));
    g_wlShmPoolInterface = reinterpret_cast<const WlInterface *>(sym("wl_shm_pool_interface"));
    if (!g.marshalFlags || !g.addListener || !g.getVersion || !g.createWrapper || !g.destroyWrapper || !g.setQueue ||
        !g.createQueue || !g.roundtrip || !g.flush || !g_wlSurfaceInterface || !g_wlRegionInterface || !g_wlRegistryInterface ||
        !g_wlBufferInterface || !g_wlShmInterface || !g_wlShmPoolInterface || !g.dispatchPending || !g_wlSeatInterface || !g_wlPointerInterface)
        return false;
    g_effectTypes[1] = &kEffectSurfaceInterface;
    g_effectTypes[2] = g_wlSurfaceInterface;
    g_effectTypes[3] = g_wlRegionInterface;
    g_shadowTypes[0] = &kShadowInterface;
    g_shadowTypes[1] = g_wlSurfaceInterface;
    g_shadowTypes[2] = g_wlBufferInterface;

    // Our own event queue, so Qt's never sees these objects' events: find the global, bind it, and read
    // the capabilities it sends.
    g.queue = g.createQueue(g.display);
    if (!g.queue)
        return false;
    void *wrapper = g.createWrapper(g.display);
    g.setQueue(static_cast<WlProxy *>(wrapper), g.queue);
    // wl_display.get_registry
    g.registry = g.marshalFlags(static_cast<WlProxy *>(wrapper), 1, g_wlRegistryInterface, g.getVersion(static_cast<WlProxy *>(wrapper)), 0, static_cast<void *>(nullptr));
    g.destroyWrapper(wrapper);
    if (!g.registry)
        return false;
    static void (*registryListener[])(void) = {reinterpret_cast<void (*)()>(onGlobal), reinterpret_cast<void (*)()>(onGlobalRemove)};
    g.addListener(g.registry, registryListener, nullptr);
    g.roundtrip(g.display, g.queue);
    if (!g.manager && !g.shadowManager && !g.seat)
        return false;
    if (g.manager) {
        static void (*managerListener[])(void) = {reinterpret_cast<void (*)()>(onCapabilities)};
        g.addListener(g.manager, managerListener, nullptr);
    }
    if (g.seat) {
        static void (*seatListener[])(void) = {reinterpret_cast<void (*)()>(onSeatCapabilities)};
        g.addListener(g.seat, seatListener, nullptr);
    }
    g.roundtrip(g.display, g.queue);     // the capabilities
    if (g.seat && (g.seatCapabilities & 1)) {
        g.pointer = g.marshalFlags(g.seat, 0, g_wlPointerInterface, 1, 0, static_cast<void *>(nullptr));
        if (g.pointer) {
            static void (*pointerListener[])(void) = {reinterpret_cast<void (*)()>(onPointerIgnored), reinterpret_cast<void (*)()>(onPointerIgnored),
                                                       reinterpret_cast<void (*)()>(onPointerIgnored), reinterpret_cast<void (*)()>(onPointerButton),
                                                       reinterpret_cast<void (*)()>(onPointerIgnored)};
            g.addListener(g.pointer, pointerListener, nullptr);
        }
    }
    g.ok = true;
    return true;
}

// the window's shape as a region: rows of the rounded corners, and the rest in one piece
WlProxy *makeRegion(int w, int h, int r) {
    WlProxy *region = g.marshalFlags(g.compositor, 1, g_wlRegionInterface, g.getVersion(g.compositor), 0, static_cast<void *>(nullptr));
    if (!region)
        return nullptr;
    const uint32_t v = g.getVersion(region);
    auto add = [&](int x, int y, int rw, int rh) {
        if (rw > 0 && rh > 0)
            g.marshalFlags(region, 1, nullptr, v, 0, x, y, rw, rh);     // wl_region.add
    };
    r = std::max(0, std::min({r, w / 2, h / 2}));
    int runStart = 0, runInset = -1;
    for (int y = 0; y <= r; ++y) {      // the top rows, merged where the inset is the same (the last one closes the run)
        int inset = y < r ? int(std::ceil(r - std::sqrt(double(r) * r - (r - y - 0.5) * (r - y - 0.5)))) : -2;
        if (inset != runInset) {
            if (runInset >= 0) {
                add(runInset, runStart, w - 2 * runInset, y - runStart);                       // top
                add(runInset, h - y, w - 2 * runInset, y - runStart);                           // bottom (mirrored)
            }
            runStart = y;
            runInset = inset;
        }
    }
    add(0, r, w, h - 2 * r);
    return region;
}

void apply() {
    QWindow *win = g.window.data();
    if (!win || !g.effect || !g.surface)
        return;
    WlProxy *region = makeRegion(win->width(), win->height(), g.radius);
    g.marshalFlags(g.effect, 1, nullptr, g.getVersion(g.effect), 0, region);   // set_blur_region
    if (region)
        g.marshalFlags(region, 0, nullptr, g.getVersion(region), kDestroyFlag);  // wl_region.destroy
    g.flush(g.display);
    // the new region takes effect with the surface's next commit: make sure one comes
    if (auto *q = qobject_cast<QQuickWindow *>(win))
        q->update();
}

void release() {
    for (auto &c : g.sizeWatch)
        QObject::disconnect(c);
    if (g.effect) {
        g.marshalFlags(g.effect, 0, nullptr, g.getVersion(g.effect), kDestroyFlag);   // destroy: the effect ends on the next commit
        g.effect = nullptr;
        if (g.display)
            g.flush(g.display);
        if (auto *q = qobject_cast<QQuickWindow *>(g.window.data()))
            q->update();
    }
    g.surface = nullptr;
    g.window = nullptr;
}


// ---- the shadow
// The shadow reaches `kBlur` pixels past the window, a little further at the bottom (light from above).
constexpr int kBlur = 22;
constexpr int kDrop = 5;
constexpr double kStrength = 0.42;

// Box blur of the alpha of `img`; three passes look like a Gaussian
void boxBlurAlpha(QImage &img, int r) {
    const int w = img.width(), h = img.height();
    std::vector<float> a(size_t(w) * h), t(a.size());
    for (int y = 0; y < h; ++y) {
        const QRgb *row = reinterpret_cast<const QRgb *>(img.constScanLine(y));
        for (int x = 0; x < w; ++x)
            a[size_t(y) * w + x] = qAlpha(row[x]) / 255.0f;
    }
    auto pass = [&](bool horizontal) {
        const int n = horizontal ? w : h, lines = horizontal ? h : w;
        for (int l = 0; l < lines; ++l) {
            auto at = [&](int i) -> float& { return horizontal ? a[size_t(l) * w + i] : a[size_t(i) * w + l]; };
            auto to = [&](int i) -> float& { return horizontal ? t[size_t(l) * w + i] : t[size_t(i) * w + l]; };
            float sum = 0;
            for (int i = -r; i <= r; ++i)
                sum += (i >= 0 && i < n) ? at(i) : 0.0f;
            for (int i = 0; i < n; ++i) {
                to(i) = sum / float(2 * r + 1);
                const int add = i + r + 1, drop = i - r;
                sum += (add < n ? at(add) : 0.0f) - (drop >= 0 ? at(drop) : 0.0f);
            }
        }
        a.swap(t);
    };
    for (int k = 0; k < 3; ++k) { pass(true); pass(false); }
    for (int y = 0; y < h; ++y) {
        QRgb *row = reinterpret_cast<QRgb *>(img.scanLine(y));
        for (int x = 0; x < w; ++x)
            row[x] = qPremultiply(qRgba(0, 0, 0, qBound(0, int(a[size_t(y) * w + x] * 255.0f + 0.5f), 255)));
    }
}

// A piece of `img` as a wl_buffer
WlProxy *makeBuffer(const QImage &img, const QRect &part, WlProxy *pool, uint8_t *mem, int &offset) {
    const int stride = part.width() * 4;
    for (int y = 0; y < part.height(); ++y)
        memcpy(mem + offset + size_t(y) * stride, img.constScanLine(part.y() + y) + part.x() * 4, size_t(stride));
    WlProxy *buf = g.marshalFlags(pool, 0, g_wlBufferInterface, g.getVersion(pool), 0, static_cast<void *>(nullptr), offset, part.width(), part.height(), stride, 0u);
    offset += stride * part.height();
    return buf;
}

void removeShadow() {
    if (g.shadow) {
        if (g.shadowSurface && g.shadowManager)
            g.marshalFlags(g.shadowManager, 1, nullptr, g.getVersion(g.shadowManager), 0, static_cast<WlProxy *>(g.shadowSurface));
        if (g.getVersion(g.shadow) >= 2)
            g.marshalFlags(g.shadow, 13, nullptr, g.getVersion(g.shadow), kDestroyFlag);
        g.shadow = nullptr;
    }
    for (WlProxy *b : g.shadowBuffers)
        g.marshalFlags(b, 0, nullptr, g.getVersion(b), kDestroyFlag);
    g.shadowBuffers.clear();
    g.shadowSurface = nullptr;
    g.shadowWindow = nullptr;
    g.shadowRadius = -1;
    if (g.display)
        g.flush(g.display);
}

}  // namespace

static bool eb_blur_wayland(QWindow *win, bool on, int radius) {
    if (!on) {
        release();
        return false;
    }
    if (!load() || !g.manager || !g.canBlur)
        return false;
    auto *ni = QGuiApplication::platformNativeInterface();
    void *surface = ni->nativeResourceForWindow("surface", win);
    if (!surface)
        return false;
    if (g.window.data() != win || g.surface != surface) {
        release();
        g.window = win;
        g.surface = surface;
        // ext_background_effect_manager_v1.get_background_effect
        g.effect = g.marshalFlags(g.manager, 1, &kEffectSurfaceInterface, g.getVersion(g.manager), 0, static_cast<void *>(nullptr), static_cast<WlProxy *>(surface));
        if (!g.effect) {
            g.surface = nullptr;
            return false;
        }
        // the shape follows the window as it is resized
        g.sizeWatch[0] = QObject::connect(win, &QWindow::widthChanged, win, [] { apply(); });
        g.sizeWatch[1] = QObject::connect(win, &QWindow::heightChanged, win, [] { apply(); });
    }
    g.radius = radius;
    apply();
    return true;
}

// Soft shadow drawn by the compositor. `radius` is the window's corner radius; 0 or less removes it.
static bool eb_shadow_wayland(QWindow *win, int radius) {
    if (radius < 0) {
        removeShadow();
        return false;
    }
    if (!load() || !g.shadowManager || !g.shm)
        return false;
    auto *ni = QGuiApplication::platformNativeInterface();
    void *surface = ni->nativeResourceForWindow("surface", win);
    if (!surface)
        return false;
    if (g.shadow && g.shadowWindow.data() == win && g.shadowSurface == surface && g.shadowRadius == radius)
        return true;
    removeShadow();

    // A blurred rounded rectangle with the window area cut out (so see-through themes show no dark patch),
    // cut into 8 pieces: corners as they are, sides 1 px wide and stretched.
    const int r = std::max(radius, 0);
    const int c = r + 2;                                
    const int padL = kBlur, padR = kBlur, padT = std::max(0, kBlur - kDrop), padB = kBlur + kDrop;
    const int innerW = 2 * c + 2, innerH = 2 * c + 2;
    const int W = padL + innerW + padR, H = padT + innerH + padB;
    QImage img(W, H, QImage::Format_ARGB32_Premultiplied);
    img.fill(Qt::transparent);
    {
        QPainter p(&img);
        p.setRenderHint(QPainter::Antialiasing);
        p.setPen(Qt::NoPen);
        p.setBrush(QColor(0, 0, 0));
        p.drawRoundedRect(QRectF(padL, padT + kDrop, innerW, innerH), r, r);
    }
    boxBlurAlpha(img, std::max(1, kBlur / 3));
    {
        QPainter p(&img);
        p.setCompositionMode(QPainter::CompositionMode_DestinationIn);
        p.fillRect(img.rect(), QColor(0, 0, 0, int(kStrength * 255)));
        p.setCompositionMode(QPainter::CompositionMode_Clear);
        p.setRenderHint(QPainter::Antialiasing);
        p.setBrush(Qt::black);
        p.setPen(Qt::NoPen);
        p.drawRoundedRect(QRectF(padL, padT, innerW, innerH), r, r);
    }

    const QRect tl(0, 0, padL + c, padT + c), tr(W - padR - c, 0, padR + c, padT + c);
    const QRect bl(0, H - padB - c, padL + c, padB + c), br(W - padR - c, H - padB - c, padR + c, padB + c);
    const QRect top(W / 2, 0, 1, padT + c), bottom(W / 2, H - padB - c, 1, padB + c);
    const QRect left(0, H / 2, padL + c, 1), right(W - padR - c, H / 2, padR + c, 1);
    const QRect parts[8] = {left, tl, top, tr, right, br, bottom, bl};
    size_t total = 0;
    for (const QRect &q : parts)
        total += size_t(q.width()) * q.height() * 4;

    int fd = memfd_create("easyboard-shadow", MFD_CLOEXEC);
    if (fd < 0)
        return false;
    if (ftruncate(fd, off_t(total)) != 0) {
        close(fd);
        return false;
    }
    void *mem = mmap(nullptr, total, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (mem == MAP_FAILED) {
        close(fd);
        return false;
    }
    WlProxy *pool = g.marshalFlags(g.shm, 0, g_wlShmPoolInterface, g.getVersion(g.shm), 0, static_cast<void *>(nullptr), fd, int32_t(total));
    if (!pool) {
        munmap(mem, total);
        close(fd);
        return false;
    }
    int offset = 0;
    std::vector<WlProxy *> buffers;
    for (const QRect &q : parts)
        buffers.push_back(makeBuffer(img, q, pool, static_cast<uint8_t *>(mem), offset));
    g.marshalFlags(pool, 1, nullptr, g.getVersion(pool), kDestroyFlag);
    munmap(mem, total);
    close(fd);

    WlProxy *shadow = g.marshalFlags(g.shadowManager, 0, &kShadowInterface, g.getVersion(g.shadowManager), 0, static_cast<void *>(nullptr), static_cast<WlProxy *>(surface));
    if (!shadow) {
        for (WlProxy *b : buffers)
            g.marshalFlags(b, 0, nullptr, g.getVersion(b), kDestroyFlag);
        return false;
    }
    for (int i = 0; i < 8; ++i)
        g.marshalFlags(shadow, uint32_t(1 + i), nullptr, g.getVersion(shadow), 0, buffers[size_t(i)]);
    auto fixed = [](int v) { return int32_t(v * 256); };
    g.marshalFlags(shadow, 9, nullptr, g.getVersion(shadow), 0, fixed(padL));
    g.marshalFlags(shadow, 10, nullptr, g.getVersion(shadow), 0, fixed(padT));
    g.marshalFlags(shadow, 11, nullptr, g.getVersion(shadow), 0, fixed(padR));
    g.marshalFlags(shadow, 12, nullptr, g.getVersion(shadow), 0, fixed(padB));
    g.marshalFlags(shadow, 0, nullptr, g.getVersion(shadow), 0);
    g.flush(g.display);

    g.shadow = shadow;
    g.shadowBuffers = buffers;
    g.shadowSurface = surface;
    g.shadowWindow = win;
    g.shadowRadius = radius;
    if (auto *q = qobject_cast<QQuickWindow *>(win))
        q->update();
    return true;
}

// The system's window menu at (x, y) in the window. True when it was asked for.
static bool eb_window_menu_wayland(QWindow *win, int x, int y) {
    if (!load() || !g.seat || !g.pointer)
        return false;
    auto *ni = QGuiApplication::platformNativeInterface();
    void *toplevel = ni->nativeResourceForWindow("xdg_toplevel", win);
    if (!toplevel)
        return false;
    g.dispatchPending(g.display, g.queue);
    if (g.pointerSerial == 0)
        return false;
    g.marshalFlags(static_cast<WlProxy *>(toplevel), 4, nullptr, g.getVersion(static_cast<WlProxy *>(toplevel)), 0, g.seat, g.pointerSerial, int32_t(x), int32_t(y));
    g.flush(g.display);
    return true;
}
#endif  // Q_OS_LINUX

// A theme asked for "blur behind the window" (or no longer does). `radius` is the window's corner radius.
// Returns true when the system blurs what is behind the main window now; false when it can't (then the
// window should keep an opaque background).
extern "C" bool easyboard_window_blur(bool on, int radius) {
    QWindow *win = nullptr;
    for (QWindow *w : QGuiApplication::topLevelWindows())
        if (qobject_cast<QQuickWindow *>(w) && w->isVisible()) {
            win = w;
            break;
        }
    if (!win)
        return false;
#if defined(Q_OS_LINUX)
    return eb_blur_wayland(win, on, radius);
#else
    Q_UNUSED(on)
    Q_UNUSED(radius)
    return false;
#endif
}

// Window shadow with the given corner radius; a negative one removes it.
extern "C" bool easyboard_window_shadow(int radius) {
    QWindow *win = nullptr;
    for (QWindow *w : QGuiApplication::topLevelWindows())
        if (qobject_cast<QQuickWindow *>(w) && w->isVisible()) {
            win = w;
            break;
        }
    if (!win)
        return false;
#if defined(Q_OS_LINUX)
    return eb_shadow_wayland(win, radius);
#else
    Q_UNUSED(radius)
    return false;
#endif
}

// The system's window menu at (x, y) in the window. False where there is none.
extern "C" bool easyboard_window_menu(int x, int y) {
    QWindow *win = nullptr;
    for (QWindow *w : QGuiApplication::topLevelWindows())
        if (qobject_cast<QQuickWindow *>(w) && w->isVisible()) {
            win = w;
            break;
        }
    if (!win)
        return false;
#if defined(Q_OS_LINUX)
    return eb_window_menu_wayland(win, x, y);
#else
    Q_UNUSED(x)
    Q_UNUSED(y)
    return false;
#endif
}
