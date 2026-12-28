// "Blur behind the window": lets a theme draw the window see-through with the system blurring what is
// behind it (<window blur="true"> in theme.xml, see Main.qml). The app can't read what is behind its own
// window, and doesn't need to: the system does the blur, and where it can't, the theme's own opaque
// background is used instead (easyboard_window_blur() returns false).
//
//   Linux (Wayland)   the ext-background-effect-v1 protocol (KDE Plasma and others)
//
// The Wayland part talks to libwayland-client directly, loaded at run time: no extra library to build
// against or to ship, and nothing happens when it is not there.

#include <QGuiApplication>
#include <QPointer>
#include <QQuickWindow>
#include <QWindow>
#include <qpa/qplatformnativeinterface.h>
#include <algorithm>
#include <cmath>
#include <cstdint>

#if defined(Q_OS_LINUX)
#include <QLibrary>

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

struct Wayland {
    bool tried = false;
    bool ok = false;
    QLibrary lib;
    WlDisplay *display = nullptr;
    WlQueue *queue = nullptr;
    WlProxy *registry = nullptr;
    WlProxy *compositor = nullptr;      // Qt's own
    WlProxy *manager = nullptr;
    bool canBlur = false;
    // what is applied to which window
    QPointer<QWindow> window;
    void *surface = nullptr;
    WlProxy *effect = nullptr;
    int radius = 0;
    QMetaObject::Connection sizeWatch[2];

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
} g;

constexpr uint32_t kDestroyFlag = 1;   // WL_MARSHAL_FLAG_DESTROY

void onGlobal(void *, WlProxy *registry, uint32_t name, const char *iface, uint32_t version) {
    if (qstrcmp(iface, "ext_background_effect_manager_v1") != 0 || g.manager)
        return;
    // wl_registry.bind
    g.manager = g.marshalFlags(registry, 0, &kManagerInterface, 1, 0, name, kManagerInterface.name, 1u, static_cast<void *>(nullptr));
    Q_UNUSED(version)
}
void onGlobalRemove(void *, WlProxy *, uint32_t) {}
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
    g_wlSurfaceInterface = reinterpret_cast<const WlInterface *>(sym("wl_surface_interface"));
    g_wlRegionInterface = reinterpret_cast<const WlInterface *>(sym("wl_region_interface"));
    g_wlRegistryInterface = reinterpret_cast<const WlInterface *>(sym("wl_registry_interface"));
    if (!g.marshalFlags || !g.addListener || !g.getVersion || !g.createWrapper || !g.destroyWrapper || !g.setQueue ||
        !g.createQueue || !g.roundtrip || !g.flush || !g_wlSurfaceInterface || !g_wlRegionInterface || !g_wlRegistryInterface)
        return false;
    g_effectTypes[1] = &kEffectSurfaceInterface;
    g_effectTypes[2] = g_wlSurfaceInterface;
    g_effectTypes[3] = g_wlRegionInterface;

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
    g.roundtrip(g.display, g.queue);     // the globals; binds the manager
    if (!g.manager)
        return false;
    static void (*managerListener[])(void) = {reinterpret_cast<void (*)()>(onCapabilities)};
    g.addListener(g.manager, managerListener, nullptr);
    g.roundtrip(g.display, g.queue);     // the capabilities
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

}  // namespace

static bool eb_blur_wayland(QWindow *win, bool on, int radius) {
    if (!on) {
        release();
        return false;
    }
    if (!load() || !g.canBlur)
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
