#include "sandbox.h"
#include <QCoreApplication>
#include <QRunnable>
#include <QThread>
#include <QDesktopServices>
#include <QDir>
#include <QElapsedTimer>
#include <QFileInfo>
#include <QGuiApplication>
#include <QLibraryInfo>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QQmlAbstractUrlInterceptor>
#include <QQmlComponent>
#include <QQmlEngine>
#include <QQmlNetworkAccessManagerFactory>
#include <QQuickGraphicsDevice>
#include <QPointer>
#include <QQuickRenderControl>
#include <algorithm>
#include <map>
#include <QtMath>
#include <QQuickRenderTarget>
#include <QSGRendererInterface>
#include <QSGSimpleTextureNode>
#include <QSGTexture>
#if QT_CONFIG(vulkan)      // (Qt on macOS is built without it)
#include <QVulkanInstance>
#endif
#include <rhi/qrhi.h>

// ---------------------------------------------------------------------------- the second engine ----
namespace {

// Every file the sandboxed code asks for (QML, JavaScript, pictures, fonts, imports) goes through here:
// only the theme's own folder and a short list of Qt's drawing modules get through.
class Jail : public QQmlAbstractUrlInterceptor {
public:
    QString themeDir;
    QString qtQml = QDir::cleanPath(QLibraryInfo::path(QLibraryInfo::QmlImportsPath));

    // Modules a theme may import: they draw, none of them reaches the system or the app.
    static bool allowedModule(QString rel) {
        static const QStringList ok = {"QtQuick", "QML", "QtQml", "QtQml/Models", "QtQml/WorkerScript", "QtQml/Base",
                                       "QtQuick/Shapes", "QtQuick/Layouts", "QtQuick/Particles", "QtQuick/Effects",
                                       "QtQuick/Window"};
        const QString last = rel.section('/', -1);
        if (last.contains('.') || last == QLatin1String("qmldir"))
            rel = rel.section('/', 0, -2);       // (a file in a module: the module counts)
        for (const QString &m : ok)
            if (rel == m || rel == m + QLatin1String("/impl"))
                return true;
        return false;
    }
    static bool inside(const QString &p, const QString &dir) { return p == dir || p.startsWith(dir + QLatin1Char('/')); }

    QUrl intercept(const QUrl &url, DataType) override {
        const QUrl blocked(QStringLiteral("file:///blocked-by-sandbox"));
        if (url.scheme() == QLatin1String("file")) {
            QString p = QDir::cleanPath(url.toLocalFile());
            const QString canon = QFileInfo(p).canonicalFilePath();     // (a link out of the folder doesn't count)
            if (!canon.isEmpty())
                p = canon;
            if (inside(p, themeDir))
                return url;
            const QString q = QFileInfo(qtQml).canonicalFilePath();
            for (const QString &base : {qtQml, q})
                if (!base.isEmpty() && inside(p, base) && allowedModule(p.mid(base.size() + 1)))
                    return url;
        } else if (url.scheme() == QLatin1String("qrc")) {
            // Qt's own modules are compiled in; the app's files (and its backend type) are not for themes
            const QString p = url.path();
            for (const QString &pre : {QStringLiteral("/qt-project.org/imports/"), QStringLiteral("/qt/qml/")})
                if (p.startsWith(pre) && allowedModule(p.mid(pre.size())))
                    return url;
        } else if (url.scheme().isEmpty()) {
            return url;                           // (relative: resolved against a base that was checked)
        }
        if (!url.path().endsWith(QLatin1String("/qmldir")))       // (looking for a module in the wrong place is normal)
            qWarning("theme sandbox: blocked %s", qPrintable(url.toString()));
        return blocked;
    }
};

// A network manager that refuses everything: no web, no files by URL.
class DenyManager : public QNetworkAccessManager {
public:
    using QNetworkAccessManager::QNetworkAccessManager;

protected:
    QNetworkReply *createRequest(Operation, const QNetworkRequest &req, QIODevice *) override {
        qWarning("theme sandbox: network blocked %s", qPrintable(req.url().toString()));
        return QNetworkAccessManager::createRequest(GetOperation, QNetworkRequest(QUrl(QStringLiteral("file:///blocked-by-sandbox"))));
    }
};
class DenyFactory : public QQmlNetworkAccessManagerFactory {
public:
    QNetworkAccessManager *create(QObject *parent) override { return new DenyManager(parent); }
};

} // namespace

// One engine for all the sandboxed parts of the theme that is on; gone when the last part is.
struct SandboxShared {
    QString dir;
    Jail jail;
    DenyFactory deny;
    std::unique_ptr<QQmlEngine> engine;
};
static std::weak_ptr<SandboxShared> g_shared;

static std::shared_ptr<SandboxShared> acquireShared(const QString &dir) {
    const QString clean = QFileInfo(dir).canonicalFilePath();
    if (auto s = g_shared.lock(); s && s->dir == clean)
        return s;
    auto s = std::make_shared<SandboxShared>();
    s->dir = clean;
    s->jail.themeDir = clean;
    s->engine = std::make_unique<QQmlEngine>();
    s->engine->setNetworkAccessManagerFactory(&s->deny);
    s->engine->addUrlInterceptor(&s->jail);
    // (no import path beyond Qt's own, and no plugin path: nothing else to load)
    g_shared = s;
    return s;
}

// A theme may not open windows of its own (a window is outside the picture it is drawn into).
namespace {
class WindowGuard : public QObject {
public:
    bool eventFilter(QObject *o, QEvent *e) override {
        if (e->type() == QEvent::Show) {
            if (auto *w = qobject_cast<QQuickWindow *>(o)) {
                if (auto s = g_shared.lock(); s && qmlEngine(w) == s->engine.get()) {
                    qWarning("theme sandbox: a theme tried to open a window");
                    w->hide();
                    w->deleteLater();
                }
            }
        }
        return false;
    }
};
} // namespace


// ---------------------------------------------------------------------------- shared by the parts ----
static QVariantMap g_hostMap;
static QString g_hostDir;
struct SandboxAtlas;
static std::vector<SandboxAtlas *> g_atlases;

static void applyHostTo(SandboxWindow *w, const QVariantMap &h) {
    if (!w)
        return;
    w->animSpeed = h.value(QStringLiteral("animSpeed"), 1).toReal();
    w->isDark = h.value(QStringLiteral("isDark"), true).toBool();
    w->systemAccent = h.value(QStringLiteral("systemAccent"), QStringLiteral("#3daee9")).toString();
    w->page = h.value(QStringLiteral("page"), QStringLiteral("board")).toString();
    w->soundPlaying = h.value(QStringLiteral("soundPlaying"), false).toBool();
    w->soundLevel = h.value(QStringLiteral("soundLevel"), 0).toReal();
    w->playing = h.value(QStringLiteral("playing")).toList();
    w->language = h.value(QStringLiteral("language"), QStringLiteral("en")).toString();
    emit w->changed();
}

static void installFileGuard() {
    static SandboxNoFiles sink;
    QDesktopServices::setUrlHandler(QStringLiteral("file"), &sink, "ignore");
}

// Called once at start-up: registers the types, and shuts the one door the sandbox can't close from inside.
extern "C" void easyboard_register_sandbox() {
    qmlRegisterType<SandboxSurface>("EasyBoard", 1, 0, "SandboxSurface");
    qmlRegisterType<SandboxPart>("EasyBoard", 1, 0, "SandboxPart");
    qmlRegisterType<SandboxHost>("EasyBoard", 1, 0, "SandboxHost");
    qApp->installEventFilter(new WindowGuard);
    // Themes can't start programs with file: links (Qt.openUrlExternally on a program in the theme's own
    // folder, say). The app opens its themes folder through easyboard_open_folder below.
    installFileGuard();
}

// The one file: link the app itself opens: a folder (the themes folder), through the system's file manager.
extern "C" void easyboard_open_folder(const char *path) {
    QDesktopServices::unsetUrlHandler(QStringLiteral("file"));
    QDesktopServices::openUrl(QUrl::fromLocalFile(QString::fromUtf8(path)));
    installFileGuard();
}

// ---------------------------------------------------------------------------- threads ----
//
// Qt draws the window on a render thread. The sandbox's items live on the GUI thread (like all QML objects)
// and are only touched by the render thread while the GUI thread waits for it. `beforeFrameBegin` is such a
// moment, and the window is not yet recording its frame then, so the sandbox can have a frame of its own:
// it is drawn there, once per window frame.

namespace {
struct FnJob : QRunnable {
    std::function<void()> f;
    explicit FnJob(std::function<void()> fn) : f(std::move(fn)) {}
    void run() override { f(); }
};

// The graphics device and render thread of a window, found by a job that runs in the render thread.
struct HostInfo {
    QRhi *rhi = nullptr;
    QThread *thread = nullptr;
    bool pending = false;
    bool failed = false;
    std::vector<std::function<void()>> waiting;
};
std::map<QQuickWindow *, HostInfo> g_hostInfo;      // (GUI thread)
} // namespace

// Runs `cont` (on the GUI thread) once the window's graphics device is known; never if there is none.
static void withHost(QQuickWindow *host, std::function<void()> cont) {
    auto &hi = g_hostInfo[host];
    if (hi.rhi) {
        cont();
        return;
    }
    if (hi.failed)
        return;
    hi.waiting.push_back(std::move(cont));
    if (hi.pending)
        return;
    hi.pending = true;
    QObject::connect(host, &QQuickWindow::sceneGraphInvalidated, host, [host] { g_hostInfo.erase(host); },
                     Qt::ConnectionType(Qt::QueuedConnection | Qt::SingleShotConnection));
    host->scheduleRenderJob(new FnJob([host] {
        auto *ri = host->rendererInterface();
        QRhi *rhi = ri ? static_cast<QRhi *>(ri->getResource(host, QSGRendererInterface::RhiResource)) : nullptr;
        QThread *t = QThread::currentThread();
        QMetaObject::invokeMethod(host, [host, rhi, t] {
            auto &h = g_hostInfo[host];
            h.pending = false;
            if (!rhi) {
                h.failed = true;
                h.waiting.clear();
                qWarning("theme sandbox: this graphics mode can't draw sandboxed themes");
                return;
            }
            h.rhi = rhi;
            h.thread = t;
            auto w = std::move(h.waiting);
            h.waiting.clear();
            for (auto &f : w)
                f();
        }, Qt::QueuedConnection);
    }), QQuickWindow::BeforeSynchronizingStage);
    host->update();
}

// ---------------------------------------------------------------------------- the texture ----

// The GPU objects of one texture. The scene graph's wrapper owns the texture itself once it is made.
struct SandboxTarget {
    QRhiTexture *tex = nullptr;
    QRhiRenderBuffer *ds = nullptr;
    QRhiTextureRenderTarget *rt = nullptr;
    QRhiRenderPassDescriptor *rp = nullptr;
    bool texTaken = false;
    ~SandboxTarget() {
        delete rt;
        delete rp;
        delete ds;
        if (!texTaken)
            delete tex;
    }
};

// One drawing surface of the sandbox: a window and render control for the second engine's items, and the
// texture they are drawn into. Created on the GUI thread, drawn in the render thread (see above).
struct SandboxCanvas {
    QPointer<QQuickWindow> host;
    QRhi *rhi = nullptr;
    std::unique_ptr<QQuickRenderControl> rc;
    std::unique_ptr<SandboxWindow> win;          // (destroyed before rc)
    std::shared_ptr<SandboxTarget> target;
    QSGTexture *wrapper = nullptr;               // the scene graph's view of the target; nodes don't own it
    struct Retired { QSGTexture *wrapper; std::shared_ptr<SandboxTarget> target; };
    std::vector<Retired> retired;                // freed a frame later: nodes may still point at them
    QSize logical{1, 1};                         // size in logical pixels (GUI thread writes it)
    QSize texPx;
    qreal dpr = 1;
    bool initialized = false;
    bool dead = false;                           // the window's graphics device is gone
    std::shared_ptr<bool> alive = std::make_shared<bool>(true);   // queued calls may arrive after this is gone
    std::function<void()> changed;               // (GUI thread) draw again: the sandbox changed
    QMetaObject::Connection cSync, cInvalid, cPolish;

    SandboxCanvas(QQuickWindow *h, QRhi *r, QThread *renderThread) : host(h), rhi(r) {
        rc = std::make_unique<QQuickRenderControl>();
        win = std::make_unique<SandboxWindow>(rc.get());
#if QT_CONFIG(vulkan)
        if (h->vulkanInstance())
            win->setVulkanInstance(h->vulkanInstance());
#endif
        win->setColor(Qt::transparent);
        win->setGraphicsDevice(QQuickGraphicsDevice::fromRhi(r));
        if (renderThread != QThread::currentThread())
            rc->prepareThread(renderThread);
        auto again = [this, a = alive] { if (*a && changed) changed(); };
        QObject::connect(rc.get(), &QQuickRenderControl::renderRequested, win.get(), again);
        QObject::connect(rc.get(), &QQuickRenderControl::sceneChanged, win.get(), again);
        // layout and polish belong to the GUI thread (the sandbox's items live there)
        cPolish = QObject::connect(h, &QQuickWindow::afterAnimating, win.get(), [this] {
            if (dead || !rc)
                return;
            rc->polishItems();
            // Qt only tells us about a change once; while frames are being made (the theme animates)
            // draw the sandbox every frame instead
            if (changed)
                changed();
        }, Qt::DirectConnection);
        cSync = QObject::connect(h, &QQuickWindow::beforeFrameBegin, win.get(), [this] { render(); }, Qt::DirectConnection);
        cInvalid = QObject::connect(h, &QQuickWindow::sceneGraphInvalidated, win.get(), [this] { release(); }, Qt::DirectConnection);
    }

    // The graphics device is going away (or this canvas is): let go of the GPU objects while it is there.
    void release() {
        if (dead)
            return;
        dead = true;
        for (auto &r : retired)
            delete r.wrapper;
        retired.clear();
        delete wrapper;
        wrapper = nullptr;
        target.reset();
        if (initialized && rc)
            rc->invalidate();
        initialized = false;
    }

    ~SandboxCanvas() {
        *alive = false;
        QObject::disconnect(cPolish);
        QObject::disconnect(cSync);
        QObject::disconnect(cInvalid);
        if (dead || !host)
            return;
        // GUI thread: the GPU objects must be freed in the render thread, with the device current
        struct Gpu {
            std::unique_ptr<QQuickRenderControl> rc;
            std::unique_ptr<SandboxWindow> win;
            std::vector<Retired> retired;
            QSGTexture *wrapper;
            std::shared_ptr<SandboxTarget> target;
            bool initialized;
            QRhi *rhi;
        };
        auto *g = new Gpu{std::move(rc), std::move(win), std::move(retired), wrapper, std::move(target), initialized, rhi};
        wrapper = nullptr;
        host->scheduleRenderJob(new FnJob([g] {
            g->rhi->makeThreadLocalNativeContextCurrent();
            for (auto &r : g->retired)
                delete r.wrapper;
            delete g->wrapper;
            g->target.reset();
            if (g->initialized)
                g->rc->invalidate();
            // the window and the render control belong to the GUI thread
            QMetaObject::invokeMethod(qApp, [g] { delete g; }, Qt::QueuedConnection);
        }), QQuickWindow::AfterSwapStage);
        host->update();
    }

    // Render thread, GUI thread waiting: draws the sandbox into its texture.
    void render() {
        if (dead || !host || !host->isVisible() || logical.isEmpty())
            return;
        rhi->makeThreadLocalNativeContextCurrent();
        if (!initialized) {
            if (!rc->initialize()) {
                dead = true;
                qWarning("theme sandbox: could not start the drawing for sandboxed themes");
                return;
            }
            initialized = true;
        }
        for (auto &r : retired)
            delete r.wrapper;
        retired.clear();
        dpr = host->effectiveDevicePixelRatio();
        const QSize px(qMax(1, qRound(logical.width() * dpr)), qMax(1, qRound(logical.height() * dpr)));
        if (px != texPx) {
            if (wrapper || target)
                retired.push_back({wrapper, target});
            wrapper = nullptr;
            auto t = std::make_shared<SandboxTarget>();
            t->tex = rhi->newTexture(QRhiTexture::RGBA8, px, 1, QRhiTexture::RenderTarget);
            t->tex->create();
            t->ds = rhi->newRenderBuffer(QRhiRenderBuffer::DepthStencil, px, 1);
            t->ds->create();
            QRhiTextureRenderTargetDescription desc{QRhiColorAttachment(t->tex)};
            desc.setDepthStencilBuffer(t->ds);
            t->rt = rhi->newTextureRenderTarget(desc);
            t->rp = t->rt->newCompatibleRenderPassDescriptor();
            t->rt->setRenderPassDescriptor(t->rp);
            t->rt->create();
            QQuickRenderTarget rt = QQuickRenderTarget::fromRhiRenderTarget(t->rt);
            rt.setDevicePixelRatio(dpr);
            win->setRenderTarget(rt);
            win->setGeometry(0, 0, logical.width(), logical.height());
            target = t;
            texPx = px;
            // the items that show it must look at the new one (they are updated from the GUI thread)
            QMetaObject::invokeMethod(win.get(), [this, a = alive] { if (*a && changed) changed(); }, Qt::QueuedConnection);
        }
        rc->beginFrame();
        rc->sync();
        rc->render();
        rc->endFrame();
    }

    // Sync phase (render thread, GUI thread waiting): the scene graph's texture for the nodes.
    QSGTexture *texture(QQuickWindow *w) {
        if (!wrapper && target && !dead) {
            wrapper = w->createTextureFromRhiTexture(target->tex, QQuickWindow::TextureHasAlphaChannel);
            target->texTaken = true;
        }
        return wrapper;
    }
};


// ---------------------------------------------------------------------------- mouse input ----
// The sandbox's windows have no screen: the mouse that reaches a SandboxSurface / SandboxPart is handed to the
// sandbox window as if it had been there, and the sandbox's own items (MouseArea, HoverHandler, ...) take it
// from there. Nothing comes back out except the cursor shape.

// Is there something at `p` (in `it`'s coordinates) that wants the mouse?
static bool takesMouse(QQuickItem *it, const QPointF &p) {
    if (!it->isVisible() || !it->isEnabled() || it->opacity() <= 0)
        return false;
    bool handlers = false;
    for (QObject *c : it->children())
        if (c->inherits("QQuickPointerHandler")) {
            handlers = true;
            break;
        }
    if ((it->acceptedMouseButtons() != Qt::NoButton || it->acceptHoverEvents() || handlers) && it->contains(p))
        return true;
    const auto kids = it->childItems();
    for (QQuickItem *k : kids)
        if (takesMouse(k, it->mapToItem(k, p)))
            return true;
    return false;
}

static void sendMouse(SandboxWindow *w, QEvent::Type t, const QPointF &pos, Qt::MouseButton b, Qt::MouseButtons bs,
                      Qt::KeyboardModifiers m) {
    QMouseEvent ev(t, pos, pos, pos, b, bs, m);
    QCoreApplication::sendEvent(w, &ev);
}

// ---------------------------------------------------------------------------- the item ----

SandboxSurface::SandboxSurface(QQuickItem *parent) : QQuickItem(parent) {
    setFlag(ItemHasContents);
    setAcceptedMouseButtons(Qt::AllButtons);
    setAcceptHoverEvents(true);
}

SandboxSurface::~SandboxSurface() { teardown(); }

void SandboxSurface::setSource(const QUrl &u) {
    if (u == m_source)
        return;
    m_source = u;
    emit sourceChanged();
    if (m_canvas)
        loadContent();
}

void SandboxSurface::setThemeDir(const QString &d) {
    if (d == m_themeDir)
        return;
    m_themeDir = d.startsWith(QLatin1String("file://")) ? QUrl(d).toLocalFile() : d;
    if (m_canvas) {
        teardown();
    }
    setup();
}

void SandboxSurface::setActive(bool a) {
    if (a == m_active)
        return;
    m_active = a;
    if (!a)
        teardown();
    else
        setup();
    emit activeChanged();
    update();
}

void SandboxSurface::setHost(const QVariantMap &m) {
    m_hostData = m;
    applyHost();
}

void SandboxSurface::applyHost() {
    if (m_canvas)
        applyHostTo(m_canvas->win.get(), m_hostData);
}

void SandboxSurface::fail(const QString &why) {
    qWarning("theme sandbox: %s", qPrintable(why));
    if (why != m_error) {
        m_error = why;
        emit errorChanged();
    }
}

void SandboxSurface::itemChange(ItemChange c, const ItemChangeData &d) {
    if (c == ItemSceneChange) {
        teardown();
        m_host = d.window;
        if (m_host)
            setup();
    }
    QQuickItem::itemChange(c, d);
}

void SandboxSurface::geometryChange(const QRectF &n, const QRectF &o) {
    QQuickItem::geometryChange(n, o);
    if (m_canvas)
        m_canvas->logical = QSize(qMax(1, qCeil(n.width())), qMax(1, qCeil(n.height())));
    if (m_root)
        m_root->setSize(n.size());
    update();
}

void SandboxSurface::teardown() {
    if (m_root) {
        delete m_root.data();
        m_root.clear();
    }
    m_canvas.reset();
    m_shared.reset();
}

// Asks for the graphics device; the drawing is built when it is known.
bool SandboxSurface::setup() {
    if (m_canvas || m_building || !m_active || !m_host || m_themeDir.isEmpty() || !m_error.isEmpty())
        return false;
    m_building = true;
    QPointer<SandboxSurface> self(this);
    QPointer<QQuickWindow> host(m_host);
    withHost(m_host, [self, host] {
        if (!self)
            return;
        self->m_building = false;
        if (host == self->m_host)
            self->build();
    });
    return true;
}

void SandboxSurface::build() {
    if (m_canvas || !m_active || !m_host || m_themeDir.isEmpty())
        return;
    const auto &hi = g_hostInfo[m_host];
    m_canvas = std::make_unique<SandboxCanvas>(m_host, hi.rhi, hi.thread);
    m_canvas->logical = QSize(qMax(1, qCeil(width())), qMax(1, qCeil(height())));
    m_canvas->changed = [this] { update(); };
    m_shared = acquireShared(m_themeDir);
    applyHost();
    loadContent();
    update();
}

void SandboxSurface::loadContent() {
    if (m_root) {
        delete m_root.data();
        m_root.clear();
    }
    if (m_source.isEmpty() || !m_shared || !m_canvas)
        return;
    QQmlComponent comp(m_shared->engine.get(), m_source);
    if (comp.isError()) {
        fail(comp.errorString());
        return;
    }
    QObject *o = comp.beginCreate(m_shared->engine->rootContext());
    m_root = qobject_cast<QQuickItem *>(o);
    if (!m_root) {
        delete o;
        fail(QStringLiteral("a theme part must be an Item"));
        return;
    }
    m_root->setParentItem(m_canvas->win->contentItem());
    m_root->setSize(size());
    comp.completeCreate();
    auto follow = [this] { if (m_root) setImplicitSize(m_root->implicitWidth(), m_root->implicitHeight()); };
    connect(m_root, &QQuickItem::implicitWidthChanged, this, follow);
    connect(m_root, &QQuickItem::implicitHeightChanged, this, follow);
    follow();
}

bool SandboxSurface::contains(const QPointF &p) const {
    return QQuickItem::contains(p) && m_root && takesMouse(m_root, p);
}
void SandboxSurface::forward(QEvent::Type t, const QPointF &local, Qt::MouseButton b, Qt::MouseButtons bs, Qt::KeyboardModifiers m) {
    if (!m_canvas)
        return;
    sendMouse(m_canvas->win.get(), t, local, b, bs, m);
    setCursor(m_canvas->win->cursor());
    update();
}
void SandboxSurface::mousePressEvent(QMouseEvent *e) {
    forward(QEvent::MouseButtonPress, e->position(), e->button(), e->buttons(), e->modifiers());
    e->accept();
}
void SandboxSurface::mouseMoveEvent(QMouseEvent *e) { forward(QEvent::MouseMove, e->position(), Qt::NoButton, e->buttons(), e->modifiers()); }
void SandboxSurface::mouseReleaseEvent(QMouseEvent *e) { forward(QEvent::MouseButtonRelease, e->position(), e->button(), e->buttons(), e->modifiers()); }
void SandboxSurface::mouseUngrabEvent() {
    if (m_canvas)
        sendMouse(m_canvas->win.get(), QEvent::MouseButtonRelease, QPointF(-1e5, -1e5), Qt::LeftButton, Qt::NoButton, Qt::NoModifier);
}
void SandboxSurface::hoverMoveEvent(QHoverEvent *e) { forward(QEvent::MouseMove, e->position(), Qt::NoButton, Qt::NoButton, e->modifiers()); }
void SandboxSurface::hoverLeaveEvent(QHoverEvent *e) { forward(QEvent::MouseMove, QPointF(-1e5, -1e5), Qt::NoButton, Qt::NoButton, e->modifiers()); }

QSGNode *SandboxSurface::updatePaintNode(QSGNode *old, UpdatePaintNodeData *) {
    auto *n = static_cast<QSGSimpleTextureNode *>(old);
    QSGTexture *t = m_canvas ? m_canvas->texture(window()) : nullptr;
    if (!t) {
        delete n;
        return nullptr;
    }
    if (!n) {
        n = new QSGSimpleTextureNode;
        n->setOwnsTexture(false);
    }
    n->setTexture(t);
    n->setTextureCoordinatesTransform(m_canvas->rhi->isYUpInFramebuffer() ? QSGSimpleTextureNode::MirrorVertically
                                                                            : QSGSimpleTextureNode::NoTransform);
    n->setRect(boundingRect());
    n->setFiltering(QSGTexture::Linear);
    return n;
}

// ---------------------------------------------------------------------------- shared by the parts ----

// All the small parts of the theme live in one picture: cells in rows, each as big as its part.
struct SandboxAtlas {
    std::unique_ptr<SandboxCanvas> canvas;
    std::shared_ptr<SandboxShared> shared;
    int cw = 512, ch = 256;                 // size of the picture, in logical pixels
    struct Shelf { int y, h, x; };
    std::vector<Shelf> shelves;
    std::map<std::pair<int, int>, std::vector<QPoint>> freeCells;
    std::vector<SandboxPart *> parts;
    QString dir;

    ~SandboxAtlas() { g_atlases.erase(std::remove(g_atlases.begin(), g_atlases.end(), this), g_atlases.end()); }

    void updateParts() {
        for (auto *p : parts)
            p->update();
    }
    void resize() { canvas->logical = QSize(cw, ch); }

    // A cell for a part of this size (the picture grows when it is full).
    bool allocate(QSize s, QPoint &out) {
        const int w = ((s.width() + 7) & ~7) + 2, h = ((s.height() + 7) & ~7) + 2;
        auto &fr = freeCells[{w, h}];
        if (!fr.empty()) {
            out = fr.back();
            fr.pop_back();
            return true;
        }
        if (w > cw)
            return false;
        for (auto &sh : shelves)
            if (sh.h == h && sh.x + w <= cw) {
                out = QPoint(sh.x, sh.y);
                sh.x += w;
                return true;
            }
        int y = 0;
        for (auto &sh : shelves)
            y += sh.h;
        if (y + h > ch) {
            while (ch < y + h && ch < 4096)
                ch *= 2;
            if (y + h > ch)
                return false;
            resize();
        }
        shelves.push_back({y, h, w});
        out = QPoint(0, y);
        return true;
    }
    void release(QPoint p, QSize s) {
        const int w = ((s.width() + 7) & ~7) + 2, h = ((s.height() + 7) & ~7) + 2;
        freeCells[{w, h}].push_back(p);
    }
};

static std::map<std::pair<QQuickWindow *, QString>, std::weak_ptr<SandboxAtlas>> g_atlasByHost;

// GUI thread, graphics device known.
static std::shared_ptr<SandboxAtlas> acquireAtlas(QQuickWindow *host, const QString &dir) {
    const auto key = std::make_pair(host, dir);
    if (auto a = g_atlasByHost[key].lock())
        return a;
    const auto &hi = g_hostInfo[host];
    if (!hi.rhi)
        return nullptr;
    auto a = std::make_shared<SandboxAtlas>();
    a->dir = dir;
    a->canvas = std::make_unique<SandboxCanvas>(host, hi.rhi, hi.thread);
    a->canvas->logical = QSize(a->cw, a->ch);
    a->shared = acquireShared(dir);
    applyHostTo(a->canvas->win.get(), g_hostMap);
    SandboxAtlas *raw = a.get();
    a->canvas->changed = [raw] { raw->updateParts(); };
    g_atlases.push_back(raw);
    g_atlasByHost[key] = a;
    return a;
}

// ---------------------------------------------------------------------------- SandboxHost ----

QVariantMap SandboxHost::host() const { return g_hostMap; }
void SandboxHost::setHost(const QVariantMap &m) {
    g_hostMap = m;
    for (auto *a : g_atlases)
        applyHostTo(a->canvas->win.get(), m);
}
QString SandboxHost::themeDir() const { return g_hostDir; }
void SandboxHost::setThemeDir(const QString &d) {
    const QString dir = d.startsWith(QLatin1String("file://")) ? QUrl(d).toLocalFile() : d;
    if (dir == g_hostDir)
        return;
    g_hostDir = dir;
    SandboxPart::reattachAll();       // (the parts of the theme that was on are drawn by the new one now)
}

// ---------------------------------------------------------------------------- SandboxPart ----

SandboxPart::SandboxPart(QQuickItem *parent) : QQuickItem(parent) {
    setFlag(ItemHasContents);
    setAcceptedMouseButtons(Qt::AllButtons);
    setAcceptHoverEvents(true);
}
SandboxPart::~SandboxPart() { detach(); }

void SandboxPart::setSource(const QUrl &u) {
    if (u == m_source)
        return;
    m_source = u;
    m_failed = false;
    detach();
    attach();
}
void SandboxPart::reattachAll() {
    std::vector<SandboxPart *> all;
    for (auto *a : g_atlases)
        all.insert(all.end(), a->parts.begin(), a->parts.end());
    for (auto *p : all) { p->detach(); p->m_failed = false; }
    for (auto *p : all) p->attach();
}
void SandboxPart::setActive(bool a) {
    if (a == m_active)
        return;
    m_active = a;
    if (a) attach(); else detach();
}
void SandboxPart::setValues(const QVariantMap &v) {
    m_values = v;
    applyValues();
}

void SandboxPart::applyValues() {
    if (!m_root)
        return;
    const QMetaObject *mo = m_root->metaObject();
    for (auto it = m_values.constBegin(); it != m_values.constEnd(); ++it) {
        const QByteArray name = it.key().toUtf8();
        if (mo->indexOfProperty(name.constData()) >= 0)
            m_root->setProperty(name.constData(), it.value());
    }
}

void SandboxPart::itemChange(ItemChange c, const ItemChangeData &d) {
    if (c == ItemSceneChange) {
        detach();
        m_host = d.window;
        if (m_host)
            attach();
    }
    QQuickItem::itemChange(c, d);
}

void SandboxPart::geometryChange(const QRectF &n, const QRectF &o) {
    QQuickItem::geometryChange(n, o);
    place();
}

void SandboxPart::attach() {
    if (m_atlas || m_waiting || !m_active || !m_host || m_source.isEmpty() || g_hostDir.isEmpty() || m_failed)
        return;
    // the graphics device is known once the window has drawn its first frame
    m_waiting = true;
    QPointer<SandboxPart> self(this);
    QPointer<QQuickWindow> host(m_host);
    withHost(m_host, [self, host] {
        if (!self)
            return;
        self->m_waiting = false;
        if (host == self->m_host && self->m_active)
            self->build();
    });
}

void SandboxPart::build() {
    if (m_atlas || !m_host || m_source.isEmpty() || g_hostDir.isEmpty() || m_failed)
        return;
    // (a part of the theme that was just switched away from: its file is not in the folder of the theme that is
    // on, and a new source follows)
    const QString dir = QFileInfo(g_hostDir).canonicalFilePath();
    if (m_source.isLocalFile() && !QFileInfo(m_source.toLocalFile()).canonicalFilePath().startsWith(dir + QLatin1Char('/')))
        return;
    m_atlas = acquireAtlas(m_host, dir);
    if (!m_atlas) {
        m_failed = true;
        return;
    }
    auto &a = *m_atlas;
    a.parts.push_back(this);
    m_cell = new QQuickItem(a.canvas->win->contentItem());
    m_cell->setClip(true);
    m_cell->setPosition(QPointF(-100000, -100000));      // (off the picture until it has a cell)
    QQmlComponent comp(a.shared->engine.get(), m_source);
    if (comp.isError()) {
        qWarning("theme sandbox: %s", qPrintable(comp.errorString()));
        m_failed = true;
        return;
    }
    QObject *o = comp.beginCreate(a.shared->engine->rootContext());
    m_root = qobject_cast<QQuickItem *>(o);
    if (!m_root) {
        delete o;
        m_failed = true;
        return;
    }
    m_root->setParentItem(m_cell);
    applyValues();
    comp.completeCreate();
    auto follow = [this] { if (m_root) { setImplicitSize(m_root->implicitWidth(), m_root->implicitHeight()); place(); } };
    connect(m_root, &QQuickItem::implicitWidthChanged, this, follow);
    connect(m_root, &QQuickItem::implicitHeightChanged, this, follow);
    follow();
}

void SandboxPart::detach() {
    m_waiting = false;
    if (!m_atlas)
        return;
    auto atlas = m_atlas;
    atlas->parts.erase(std::remove(atlas->parts.begin(), atlas->parts.end(), this), atlas->parts.end());
    if (!m_cellSize.isEmpty())
        atlas->release(QPoint(qRound(m_cellRect.x()) - 1, qRound(m_cellRect.y()) - 1), m_cellSize);
    m_cellSize = QSize();
    delete m_cell.data();     // (and the root in it)
    m_root.clear();
    m_atlas.reset();
}

void SandboxPart::place() {
    if (!m_atlas || !m_root || !m_cell)
        return;
    QSize want(qCeil(width()), qCeil(height()));
    if (want.isEmpty())
        want = QSize(qCeil(m_root->implicitWidth()), qCeil(m_root->implicitHeight()));
    if (want.isEmpty() || want == m_cellSize)
        return;
    auto &a = *m_atlas;
    if (!m_cellSize.isEmpty())
        a.release(QPoint(qRound(m_cellRect.x()) - 1, qRound(m_cellRect.y()) - 1), m_cellSize);
    m_cellSize = QSize();
    QPoint p;
    if (!a.allocate(want, p)) {
        qWarning("theme sandbox: no room for another part");
        return;
    }
    m_cellSize = want;
    m_cellRect = QRectF(p.x() + 1, p.y() + 1, want.width(), want.height());
    m_cell->setPosition(m_cellRect.topLeft());
    m_cell->setSize(want);
    m_root->setSize(want);
    update();
}

bool SandboxPart::contains(const QPointF &p) const {
    return QQuickItem::contains(p) && m_root && !m_cellSize.isEmpty() && takesMouse(m_root, p);
}
void SandboxPart::forward(QEvent::Type t, const QPointF &local, Qt::MouseButton b, Qt::MouseButtons bs, Qt::KeyboardModifiers m) {
    if (!m_atlas || m_cellSize.isEmpty())
        return;
    auto *win = m_atlas->canvas->win.get();
    // (the part's cell is where it is in the atlas picture)
    sendMouse(win, t, local.x() < -1e4 ? local : local + m_cellRect.topLeft(), b, bs, m);
    setCursor(win->cursor());
    update();
}
void SandboxPart::mousePressEvent(QMouseEvent *e) {
    forward(QEvent::MouseButtonPress, e->position(), e->button(), e->buttons(), e->modifiers());
    e->accept();
}
void SandboxPart::mouseMoveEvent(QMouseEvent *e) { forward(QEvent::MouseMove, e->position(), Qt::NoButton, e->buttons(), e->modifiers()); }
void SandboxPart::mouseReleaseEvent(QMouseEvent *e) { forward(QEvent::MouseButtonRelease, e->position(), e->button(), e->buttons(), e->modifiers()); }
void SandboxPart::mouseUngrabEvent() {
    if (m_atlas)
        sendMouse(m_atlas->canvas->win.get(), QEvent::MouseButtonRelease, QPointF(-1e5, -1e5), Qt::LeftButton, Qt::NoButton, Qt::NoModifier);
}
void SandboxPart::hoverMoveEvent(QHoverEvent *e) { forward(QEvent::MouseMove, e->position(), Qt::NoButton, Qt::NoButton, e->modifiers()); }
void SandboxPart::hoverLeaveEvent(QHoverEvent *e) { forward(QEvent::MouseMove, QPointF(-1e5, -1e5), Qt::NoButton, Qt::NoButton, e->modifiers()); }

QSGNode *SandboxPart::updatePaintNode(QSGNode *old, UpdatePaintNodeData *) {
    auto *n = static_cast<QSGSimpleTextureNode *>(old);
    QSGTexture *t = m_atlas && !m_cellSize.isEmpty() ? m_atlas->canvas->texture(window()) : nullptr;
    if (!t) {
        delete n;
        return nullptr;
    }
    if (!n) {
        n = new QSGSimpleTextureNode;
        n->setOwnsTexture(false);        // (the canvas owns it)
    }
    auto &c = *m_atlas->canvas;
    const qreal d = c.dpr;
    n->setTexture(t);
    n->setTextureCoordinatesTransform(c.rhi->isYUpInFramebuffer() ? QSGSimpleTextureNode::MirrorVertically
                                                                    : QSGSimpleTextureNode::NoTransform);
    // (a y-up device has the picture's top at the end of the texture)
    QRectF src(m_cellRect.x() * d, m_cellRect.y() * d, m_cellRect.width() * d, m_cellRect.height() * d);
    if (c.rhi->isYUpInFramebuffer())
        src.moveTop((m_atlas->ch - m_cellRect.y() - m_cellRect.height()) * d);
    n->setSourceRect(src);
    n->setRect(boundingRect());
    n->setFiltering(QSGTexture::Linear);
    return n;
}
