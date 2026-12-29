// Two things the window asks the system for:
//
// "Blur behind the window": lets a theme draw the window see-through with the system blurring what is
// behind it (<window blur="true"> in theme.xml, see Main.qml). The app can't read what is behind its own
// window, and doesn't need to: the system does the blur, and where it can't, the theme's own opaque
// background is used instead (easyboard_window_blur() returns false).
//
//   Linux (Wayland)   the ext-background-effect-v1 protocol (KDE Plasma and others)
//   Linux (X11)       KDE's _KDE_NET_WM_BLUR_BEHIND_REGION window property
//   Windows 11        the system's acrylic backdrop (22H2 and newer)
//   macOS             an NSVisualEffectView under the window's own view
//
// "A shadow around the window": a window without a system title bar gets none unless it asks for one.
//
//   Linux (Wayland)   KDE's org_kde_kwin_shadow protocol: the shadow is drawn once into 8 small pictures
//                     that KWin stretches around the window
//   Linux (X11)       the same pictures as pixmaps, through KDE's _KDE_NET_WM_SHADOW property
//   Windows           the system's own shadow: the window gets the thick frame style (which takes no room, see
//                     WM_NCCALCSIZE below) and a thin DWM frame
//   macOS             NSWindow's shadow, which follows the shape of what the window shows
//
// "The system's window menu", opened by the title bar's right click and icon click: easyboard_window_menu().
//
//   Linux (Wayland)   xdg_toplevel.show_window_menu, which needs the serial of the last click, so a pointer
//                     of our own listens for clicks
//   Windows           the window's system menu
//
// The Wayland part talks to libwayland-client directly, loaded at run time: no extra library to build
// against or to ship, and nothing happens when it is not there.

#include <QGuiApplication>
#include <cstdlib>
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

// The shadow drawn once: a blurred rounded rectangle with the window area cut out (so see-through themes show no
// dark patch), cut into 8 pieces: corners as they are, sides 1 px wide and stretched. `parts` are in the order
// left, top-left, top, top-right, right, bottom-right, bottom, bottom-left.
struct ShadowPieces {
    QImage img;
    QRect parts[8];
    int padL, padT, padR, padB;
};

ShadowPieces buildShadow(int radius) {
    ShadowPieces sp;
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
    for (int i = 0; i < 8; ++i)
        sp.parts[i] = parts[i];
    sp.img = img;
    sp.padL = padL; sp.padT = padT; sp.padR = padR; sp.padB = padB;
    return sp;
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

    const ShadowPieces sp = buildShadow(radius);
    const QImage &img = sp.img;
    const int padL = sp.padL, padT = sp.padT, padR = sp.padR, padB = sp.padB;
    const QRect *parts = sp.parts;
    size_t total = 0;
    for (int i = 0; i < 8; ++i)
        total += size_t(parts[i].width()) * parts[i].height() * 4;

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
    for (int i = 0; i < 8; ++i)
        buffers.push_back(makeBuffer(img, parts[i], pool, static_cast<uint8_t *>(mem), offset));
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

// ---- X11 (KDE's KWin): the same two things as window properties; other window managers ignore them
// libxcb is loaded at run time, like libwayland-client: nothing to build against or ship.
namespace x11 {

struct Cookie { unsigned sequence; };
struct AtomReply { uint8_t responseType, pad0; uint16_t sequence; uint32_t length; uint32_t atom; };
struct Screen { uint32_t root; };   // (only the first field is needed)
struct ScreenIterator { Screen *data; int rem; int index; };

struct Lib {
    bool tried = false, ok = false;
    void *(*getSetup)(void *) = nullptr;
    ScreenIterator (*rootsIterator)(const void *) = nullptr;
    Cookie (*internAtom)(void *, uint8_t, uint16_t, const char *) = nullptr;
    AtomReply *(*internAtomReply)(void *, Cookie, void *) = nullptr;
    Cookie (*changeProperty)(void *, uint8_t, uint32_t, uint32_t, uint32_t, uint8_t, uint32_t, const void *) = nullptr;
    Cookie (*deleteProperty)(void *, uint32_t, uint32_t) = nullptr;
    uint32_t (*generateId)(void *) = nullptr;
    Cookie (*createPixmap)(void *, uint8_t, uint32_t, uint32_t, uint16_t, uint16_t) = nullptr;
    Cookie (*freePixmap)(void *, uint32_t) = nullptr;
    Cookie (*createGc)(void *, uint32_t, uint32_t, uint32_t, const void *) = nullptr;
    Cookie (*freeGc)(void *, uint32_t) = nullptr;
    Cookie (*putImage)(void *, uint8_t, uint32_t, uint32_t, uint16_t, uint16_t, int16_t, int16_t, uint8_t, uint8_t, uint32_t, const uint8_t *) = nullptr;
    int (*flush)(void *) = nullptr;
};
Lib lib;
void *conn = nullptr;

bool load() {
    if (lib.tried)
        return lib.ok;
    lib.tried = true;
    QLibrary l(QStringLiteral("xcb"), 1);
    if (!l.load())
        return false;
#define EB_SYM(field, name) lib.field = reinterpret_cast<decltype(lib.field)>(l.resolve(name)); if (!lib.field) return false;
    EB_SYM(getSetup, "xcb_get_setup")
    EB_SYM(rootsIterator, "xcb_setup_roots_iterator")
    EB_SYM(internAtom, "xcb_intern_atom")
    EB_SYM(internAtomReply, "xcb_intern_atom_reply")
    EB_SYM(changeProperty, "xcb_change_property")
    EB_SYM(deleteProperty, "xcb_delete_property")
    EB_SYM(generateId, "xcb_generate_id")
    EB_SYM(createPixmap, "xcb_create_pixmap")
    EB_SYM(freePixmap, "xcb_free_pixmap")
    EB_SYM(createGc, "xcb_create_gc")
    EB_SYM(freeGc, "xcb_free_gc")
    EB_SYM(putImage, "xcb_put_image")
    EB_SYM(flush, "xcb_flush")
#undef EB_SYM
    auto *ni = QGuiApplication::platformNativeInterface();
    conn = ni ? ni->nativeResourceForIntegration("connection") : nullptr;
    lib.ok = conn != nullptr;
    return lib.ok;
}

uint32_t atom(const char *name) {
    AtomReply *r = lib.internAtomReply(conn, lib.internAtom(conn, 0, uint16_t(std::strlen(name)), name), nullptr);
    if (!r)
        return 0;
    const uint32_t a = r->atom;
    std::free(r);
    return a;
}

struct State {
    QPointer<QWindow> blurWin;
    int blurRadius = 0;
    QMetaObject::Connection blurWatch[2];
    QPointer<QWindow> shadowWin;
    int shadowRadius = -1;
    std::vector<uint32_t> pixmaps;
};
State st;

// The blur region: the window's rectangle with its rounded corners cut off, as one rectangle for the middle and one
// pixel row each for the corners (x, y, width, height in device pixels).
void applyBlur() {
    QWindow *win = st.blurWin.data();
    if (!win)
        return;
    static const uint32_t prop = atom("_KDE_NET_WM_BLUR_BEHIND_REGION");
    if (!prop)
        return;
    const double dpr = win->devicePixelRatio();
    const int w = int(win->width() * dpr), h = int(win->height() * dpr);
    const int r = std::min(int(st.blurRadius * dpr), std::min(w, h) / 2);
    std::vector<uint32_t> rects;
    auto add = [&](int x, int y, int rw, int rh) {
        rects.push_back(uint32_t(x)); rects.push_back(uint32_t(y)); rects.push_back(uint32_t(rw)); rects.push_back(uint32_t(rh));
    };
    for (int y = 0; y < r; ++y) {
        const double dy = r - y - 0.5;
        const int inset = r - int(std::sqrt(std::max(0.0, double(r) * r - dy * dy)));
        add(inset, y, w - 2 * inset, 1);
        add(inset, h - 1 - y, w - 2 * inset, 1);
    }
    add(0, r, w, h - 2 * r);
    lib.changeProperty(conn, 0 /* replace */, uint32_t(win->winId()), prop, 6 /* CARDINAL */, 32, uint32_t(rects.size()), rects.data());
    lib.flush(conn);
}

void releaseBlur() {
    for (auto &c : st.blurWatch)
        QObject::disconnect(c);
    if (QWindow *win = st.blurWin.data(); win && load()) {
        static const uint32_t prop = atom("_KDE_NET_WM_BLUR_BEHIND_REGION");
        if (prop) {
            lib.deleteProperty(conn, uint32_t(win->winId()), prop);
            lib.flush(conn);
        }
    }
    st.blurWin = nullptr;
}

void removeShadow() {
    if (QWindow *win = st.shadowWin.data(); win && load()) {
        static const uint32_t prop = atom("_KDE_NET_WM_SHADOW");
        if (prop)
            lib.deleteProperty(conn, uint32_t(win->winId()), prop);
    }
    if (lib.ok)
        for (uint32_t pm : st.pixmaps)
            lib.freePixmap(conn, pm);
    if (lib.ok)
        lib.flush(conn);
    st.pixmaps.clear();
    st.shadowWin = nullptr;
    st.shadowRadius = -1;
}

}  // namespace x11

static bool eb_blur_x11(QWindow *win, bool on, int radius) {
    if (!on) {
        x11::releaseBlur();
        return false;
    }
    if (!x11::load())
        return false;
    if (x11::st.blurWin.data() != win) {
        x11::releaseBlur();
        x11::st.blurWin = win;
        // the shape follows the window as it is resized
        x11::st.blurWatch[0] = QObject::connect(win, &QWindow::widthChanged, win, [] { x11::applyBlur(); });
        x11::st.blurWatch[1] = QObject::connect(win, &QWindow::heightChanged, win, [] { x11::applyBlur(); });
    }
    x11::st.blurRadius = radius;
    x11::applyBlur();
    return true;
}

static bool eb_shadow_x11(QWindow *win, int radius) {
    if (radius < 0) {
        x11::removeShadow();
        return false;
    }
    if (!x11::load())
        return false;
    if (x11::st.shadowWin.data() == win && x11::st.shadowRadius == radius)
        return true;
    x11::removeShadow();
    static const uint32_t prop = x11::atom("_KDE_NET_WM_SHADOW");
    if (!prop)
        return false;
    const uint32_t root = x11::lib.rootsIterator(x11::lib.getSetup(x11::conn)).data->root;
    const ShadowPieces sp = buildShadow(radius);
    // KWin wants the pieces clockwise from the top: top, top-right, right, bottom-right, bottom, bottom-left, left, top-left
    static const int order[8] = {2, 3, 4, 5, 6, 7, 0, 1};
    std::vector<uint32_t> data;
    for (int i = 0; i < 8; ++i) {
        const QRect &q = sp.parts[order[i]];
        const QImage piece = sp.img.copy(q).convertToFormat(QImage::Format_ARGB32_Premultiplied);
        const uint32_t pm = x11::lib.generateId(x11::conn), gc = x11::lib.generateId(x11::conn);
        x11::lib.createPixmap(x11::conn, 32, pm, root, uint16_t(q.width()), uint16_t(q.height()));
        x11::lib.createGc(x11::conn, gc, pm, 0, nullptr);
        for (int y = 0; y < q.height(); ++y)   // (one row per request: no request gets too big)
            x11::lib.putImage(x11::conn, 2 /* ZPixmap */, pm, gc, uint16_t(q.width()), 1, 0, int16_t(y), 0, 32, uint32_t(q.width() * 4), piece.constScanLine(y));
        x11::lib.freeGc(x11::conn, gc);
        x11::st.pixmaps.push_back(pm);
        data.push_back(pm);
    }
    // the shadow reaches this far past the window: top, right, bottom, left
    data.push_back(uint32_t(sp.padT)); data.push_back(uint32_t(sp.padR)); data.push_back(uint32_t(sp.padB)); data.push_back(uint32_t(sp.padL));
    x11::lib.changeProperty(x11::conn, 0, uint32_t(win->winId()), prop, 6 /* CARDINAL */, 32, uint32_t(data.size()), data.data());
    x11::lib.flush(x11::conn);
    x11::st.shadowWin = win;
    x11::st.shadowRadius = radius;
    return true;
}
#endif  // Q_OS_LINUX

#if defined(Q_OS_WIN)
// ---- Windows: the system draws the shadow (and, on Windows 11, the rounded corners and the blur) of a window that
// has the "thick frame" style. EasyBoard's window has no system title bar, so it is given that style here and
// WM_NCCALCSIZE says the frame takes no room: the whole window stays EasyBoard's own. Everything is loaded at
// run time and a call that fails just does nothing (the window then looks as it did before).
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <QAbstractNativeEventFilter>
#include <QLibrary>

namespace winfx {

struct Margins { int left, right, top, bottom; };
using SetAttrFn = HRESULT(WINAPI *)(HWND, DWORD, LPCVOID, DWORD);
using ExtendFn = HRESULT(WINAPI *)(HWND, const Margins *);
using DpiFn = UINT(WINAPI *)(HWND);
using MetricFn = int(WINAPI *)(int, UINT);
using VersionFn = LONG(WINAPI *)(OSVERSIONINFOW *);

struct Api {
    bool tried = false;
    SetAttrFn setAttr = nullptr;
    ExtendFn extend = nullptr;
    DpiFn dpi = nullptr;
    MetricFn metric = nullptr;
    DWORD build = 0;
};
Api api;

const Api &load() {
    if (api.tried)
        return api;
    api.tried = true;
    static QLibrary dwm(QStringLiteral("dwmapi")), user(QStringLiteral("user32")), nt(QStringLiteral("ntdll"));
    if (dwm.load()) {
        api.setAttr = reinterpret_cast<SetAttrFn>(dwm.resolve("DwmSetWindowAttribute"));
        api.extend = reinterpret_cast<ExtendFn>(dwm.resolve("DwmExtendFrameIntoClientArea"));
    }
    if (user.load()) {
        api.dpi = reinterpret_cast<DpiFn>(user.resolve("GetDpiForWindow"));
        api.metric = reinterpret_cast<MetricFn>(user.resolve("GetSystemMetricsForDpi"));
    }
    if (nt.load()) {
        if (auto v = reinterpret_cast<VersionFn>(nt.resolve("RtlGetVersion"))) {
            OSVERSIONINFOW info{};
            info.dwOSVersionInfoSize = sizeof(info);
            if (v(&info) == 0)
                api.build = info.dwBuildNumber;
        }
    }
    return api;
}

// The window's frame takes no room: the client area is the whole window (and when maximized, the screen's work area).
class Filter : public QAbstractNativeEventFilter {
public:
    HWND hwnd = nullptr;
    bool nativeEventFilter(const QByteArray &type, void *message, qintptr *result) override {
        if (!hwnd || type != "windows_generic_MSG")
            return false;
        MSG *m = static_cast<MSG *>(message);
        if (m->hwnd != hwnd || m->message != WM_NCCALCSIZE || !m->wParam)
            return false;
        auto *p = reinterpret_cast<NCCALCSIZE_PARAMS *>(m->lParam);
        if (IsZoomed(hwnd) && api.dpi && api.metric) {
            // a maximized window with a frame reaches over the screen's edges by the frame's width
            const UINT dpi = api.dpi(hwnd);
            const int fx = api.metric(SM_CXFRAME, dpi) + api.metric(SM_CXPADDEDBORDER, dpi);
            const int fy = api.metric(SM_CYFRAME, dpi) + api.metric(SM_CXPADDEDBORDER, dpi);
            p->rgrc[0].left += fx;
            p->rgrc[0].right -= fx;
            p->rgrc[0].top += fy;
            p->rgrc[0].bottom -= fy;
        }
        *result = 0;
        return true;
    }
};
Filter filter;
bool filterInstalled = false;
QPointer<QWindow> framed;
bool wantShadow = false, wantBlur = false;

// The thick frame style (what makes the system draw a shadow), once per window.
bool frame(QWindow *win) {
    const Api &a = load();
    if (!a.extend || !a.setAttr)
        return false;
    HWND hwnd = reinterpret_cast<HWND>(win->winId());
    if (!hwnd)
        return false;
    if (framed.data() != win || filter.hwnd != hwnd) {
        if (!filterInstalled) {
            QCoreApplication::instance()->installNativeEventFilter(&filter);
            filterInstalled = true;
        }
        filter.hwnd = hwnd;
        framed = win;
        LONG_PTR style = GetWindowLongPtrW(hwnd, GWL_STYLE);
        style |= WS_THICKFRAME | WS_MINIMIZEBOX | WS_MAXIMIZEBOX | WS_SYSMENU;
        SetWindowLongPtrW(hwnd, GWL_STYLE, style);
        SetWindowPos(hwnd, nullptr, 0, 0, 0, 0, SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOOWNERZORDER);
    }
    return true;
}

// The glass behind the window: the whole client area for the blur, a thin edge for the shadow, none for neither.
void extendFrame(HWND hwnd) {
    const Margins m = wantBlur ? Margins{-1, -1, -1, -1} : wantShadow ? Margins{1, 1, 1, 1} : Margins{0, 0, 0, 0};
    api.extend(hwnd, &m);
}

}  // namespace winfx

static bool eb_shadow_win(QWindow *win, int radius) {
    if (!winfx::frame(win))
        return false;
    HWND hwnd = reinterpret_cast<HWND>(win->winId());
    winfx::wantShadow = radius >= 0;
    winfx::extendFrame(hwnd);
    if (winfx::api.build >= 22000) {
        // Windows 11 rounds the corners (and the shadow follows): 8 px, or none for a square window
        const DWORD corners = radius > 0 ? 2 /* DWMWCP_ROUND */ : 1 /* DWMWCP_DONOTROUND */;
        winfx::api.setAttr(hwnd, 33 /* DWMWA_WINDOW_CORNER_PREFERENCE */, &corners, sizeof(corners));
        const DWORD none = 0xFFFFFFFE;   // DWMWA_COLOR_NONE: no thin border line around the window
        winfx::api.setAttr(hwnd, 34 /* DWMWA_BORDER_COLOR */, &none, sizeof(none));
    }
    return radius >= 0;
}

static bool eb_blur_win(QWindow *win, bool on) {
    // the system's acrylic backdrop exists from Windows 11 22H2
    if (!winfx::frame(win) || winfx::api.build < 22621)
        return false;
    HWND hwnd = reinterpret_cast<HWND>(win->winId());
    winfx::wantBlur = on;
    winfx::extendFrame(hwnd);
    const DWORD type = on ? 3 /* DWMSBT_TRANSIENTWINDOW: acrylic */ : 1 /* DWMSBT_NONE */;
    const bool ok = SUCCEEDED(winfx::api.setAttr(hwnd, 38 /* DWMWA_SYSTEMBACKDROP_TYPE */, &type, sizeof(type)));
    return on && ok;
}

static bool eb_menu_win(QWindow *win, int x, int y) {
    HWND hwnd = reinterpret_cast<HWND>(win->winId());
    HMENU menu = hwnd ? GetSystemMenu(hwnd, FALSE) : nullptr;
    if (!menu)
        return false;
    const double dpr = win->devicePixelRatio();
    POINT pt{LONG(x * dpr), LONG(y * dpr)};
    ClientToScreen(hwnd, &pt);
    const int cmd = int(TrackPopupMenu(menu, TPM_RETURNCMD | TPM_LEFTALIGN | TPM_TOPALIGN, pt.x, pt.y, 0, hwnd, nullptr));
    if (cmd)
        PostMessageW(hwnd, WM_SYSCOMMAND, WPARAM(cmd), 0);
    return true;
}
#endif  // Q_OS_WIN

#if defined(Q_OS_MACOS)
extern "C" bool easyboard_mac_blur(uintptr_t view, bool on, int radius);     // cpp/mac_app.mm
extern "C" bool easyboard_mac_shadow(uintptr_t view, int radius);
#endif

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
    if (QGuiApplication::platformName() == QLatin1String("xcb"))
        return eb_blur_x11(win, on, radius);
    return eb_blur_wayland(win, on, radius);
#elif defined(Q_OS_MACOS)
    return easyboard_mac_blur(uintptr_t(win->winId()), on, radius);
#elif defined(Q_OS_WIN)
    Q_UNUSED(radius)
    return eb_blur_win(win, on);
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
    if (QGuiApplication::platformName() == QLatin1String("xcb"))
        return eb_shadow_x11(win, radius);
    return eb_shadow_wayland(win, radius);
#elif defined(Q_OS_MACOS)
    return easyboard_mac_shadow(uintptr_t(win->winId()), radius);
#elif defined(Q_OS_WIN)
    return eb_shadow_win(win, radius);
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
#elif defined(Q_OS_WIN)
    return eb_menu_win(win, x, y);
#else
    Q_UNUSED(x)
    Q_UNUSED(y)
    return false;
#endif
}

// The corner radius the system gives windows here, when EasyBoard's own rounded corners should match it
// (Windows 11: 8 px); 0 elsewhere.
extern "C" int easyboard_platform_window_radius() {
#if defined(Q_OS_WIN)
    return winfx::load().build >= 22000 ? 8 : 0;
#else
    return 0;
#endif
}
