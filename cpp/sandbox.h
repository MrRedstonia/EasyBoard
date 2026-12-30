// Sandboxed theme code: QML parts of a theme (background, overlay, ...) run in a second QML engine that
// has nothing of the app in it, and are drawn into a texture shared with the main window.
#pragma once
#include <QQuickItem>
#include <QQuickWindow>
#include <QMouseEvent>
#include <QHoverEvent>
#include <QUrl>
#include <QVariantList>
#include <QVariantMap>
#include <QPointer>
#include <memory>

class QQuickRenderControl;
class QRhi;
struct SandboxShared;
struct SandboxAtlas;
struct SandboxCanvas;
struct SandboxTarget;

// What the sandboxed code sees as Window.window: only these properties exist.
class SandboxWindow : public QQuickWindow {
    Q_OBJECT
    Q_PROPERTY(qreal animSpeed MEMBER animSpeed NOTIFY changed)
    Q_PROPERTY(bool isDark MEMBER isDark NOTIFY changed)
    Q_PROPERTY(QString systemAccent MEMBER systemAccent NOTIFY changed)
    Q_PROPERTY(QString page MEMBER page NOTIFY changed)
    Q_PROPERTY(bool soundPlaying MEMBER soundPlaying NOTIFY changed)
    Q_PROPERTY(qreal soundLevel MEMBER soundLevel NOTIFY changed)
    Q_PROPERTY(QVariantList playing MEMBER playing NOTIFY changed)
    Q_PROPERTY(QString language MEMBER language NOTIFY changed)
public:
    using QQuickWindow::QQuickWindow;
    qreal animSpeed = 1;
    bool isDark = true;
    QString systemAccent = QStringLiteral("#3daee9");
    QString page = QStringLiteral("board");
    bool soundPlaying = false;
    qreal soundLevel = 0;
    QVariantList playing;
    QString language = QStringLiteral("en");
signals:
    void changed();
};

// Receives the file: links that themes (or anyone) try to open with the system, and drops them.
class SandboxNoFiles : public QObject {
    Q_OBJECT
public slots:
    void ignore(const QUrl &) {}
};

class SandboxSurface : public QQuickItem {
    Q_OBJECT
    Q_PROPERTY(QUrl source READ source WRITE setSource NOTIFY sourceChanged)
    Q_PROPERTY(QString themeDir READ themeDir WRITE setThemeDir)
    // false: nothing is kept (no engine objects, no texture), like a Loader that is not active
    Q_PROPERTY(bool active READ active WRITE setActive NOTIFY activeChanged)
    // animSpeed, isDark, systemAccent, page, soundPlaying, soundLevel, playing, language
    Q_PROPERTY(QVariantMap host READ host WRITE setHost)
    // empty, or why the theme's code could not be run
    Q_PROPERTY(QString error READ error NOTIFY errorChanged)
public:
    explicit SandboxSurface(QQuickItem *parent = nullptr);
    ~SandboxSurface() override;
    QUrl source() const { return m_source; }
    void setSource(const QUrl &u);
    QString themeDir() const { return m_themeDir; }
    void setThemeDir(const QString &d);
    bool active() const { return m_active; }
    void setActive(bool a);
    QVariantMap host() const { return m_hostData; }
    void setHost(const QVariantMap &m);
    QString error() const { return m_error; }
signals:
    void sourceChanged();
    void activeChanged();
    void errorChanged();

public:
    // Mouse input: only where the theme's code has something that takes the mouse (a MouseArea, a hover or tap
    // handler, ...), so a picture that only draws never gets in the way of the app under it.
    bool contains(const QPointF &p) const override;

protected:
    QSGNode *updatePaintNode(QSGNode *, UpdatePaintNodeData *) override;
    void itemChange(ItemChange, const ItemChangeData &) override;
    void geometryChange(const QRectF &, const QRectF &) override;
    void mousePressEvent(QMouseEvent *e) override;
    void mouseMoveEvent(QMouseEvent *e) override;
    void mouseReleaseEvent(QMouseEvent *e) override;
    void mouseUngrabEvent() override;
    void hoverMoveEvent(QHoverEvent *e) override;
    void hoverLeaveEvent(QHoverEvent *e) override;

private:
    void forward(QEvent::Type t, const QPointF &local, Qt::MouseButton b, Qt::MouseButtons bs, Qt::KeyboardModifiers m);
    void build();      // (once the graphics device is known)
    bool setup();
    void teardown();
    void loadContent();
    void applyHost();
    void fail(const QString &why);
    QUrl m_source;
    QString m_themeDir;
    QString m_error;
    bool m_active = true;
    QVariantMap m_hostData;
    QQuickWindow *m_host = nullptr;
    std::shared_ptr<SandboxShared> m_shared;
    std::unique_ptr<SandboxCanvas> m_canvas;
    QPointer<QQuickItem> m_root;
    bool m_building = false;
};

// What the sandboxed code may know about the app, set once (from Main.qml) and shared by all parts:
// animSpeed, isDark, systemAccent, page, soundPlaying, soundLevel, playing, language; and the theme's folder.
class SandboxHost : public QObject {
    Q_OBJECT
    Q_PROPERTY(QVariantMap host READ host WRITE setHost)
    Q_PROPERTY(QString themeDir READ themeDir WRITE setThemeDir)
public:
    explicit SandboxHost(QObject *parent = nullptr) : QObject(parent) {}
    QVariantMap host() const;
    void setHost(const QVariantMap &m);
    QString themeDir() const;
    void setThemeDir(const QString &d);
};

// One small QML part of a theme (<replace>: the ID pill, a progress bar, ...), drawn by the sandbox.
// All the parts share one picture (an atlas) that is drawn once a frame, so a board full of tiles costs
// one texture and one drawing pass, not one of each per tile.
class SandboxPart : public QQuickItem {
    Q_OBJECT
    Q_PROPERTY(QUrl source READ source WRITE setSource)
    Q_PROPERTY(bool active READ active WRITE setActive)
    // property name -> value, set on the part's root item (names the part does not declare are skipped)
    Q_PROPERTY(QVariantMap values READ values WRITE setValues)
public:
    explicit SandboxPart(QQuickItem *parent = nullptr);
    static void reattachAll();
    ~SandboxPart() override;
    QUrl source() const { return m_source; }
    void setSource(const QUrl &u);
    bool active() const { return m_active; }
    void setActive(bool a);
    QVariantMap values() const { return m_values; }
    void setValues(const QVariantMap &v);

    bool contains(const QPointF &p) const override;

protected:
    QSGNode *updatePaintNode(QSGNode *, UpdatePaintNodeData *) override;
    void itemChange(ItemChange, const ItemChangeData &) override;
    void geometryChange(const QRectF &, const QRectF &) override;
    void mousePressEvent(QMouseEvent *e) override;
    void mouseMoveEvent(QMouseEvent *e) override;
    void mouseReleaseEvent(QMouseEvent *e) override;
    void mouseUngrabEvent() override;
    void hoverMoveEvent(QHoverEvent *e) override;
    void hoverLeaveEvent(QHoverEvent *e) override;

private:
    void forward(QEvent::Type t, const QPointF &local, Qt::MouseButton b, Qt::MouseButtons bs, Qt::KeyboardModifiers m);
    friend struct SandboxAtlas;
struct SandboxCanvas;
    void attach();
    void build();
    void detach();
    void place();           // (re)claim a cell of the right size
    void applyValues();
    QUrl m_source;
    bool m_active = true;
    QVariantMap m_values;
    QQuickWindow *m_host = nullptr;
    std::shared_ptr<SandboxAtlas> m_atlas;
    QPointer<QQuickItem> m_cell;      // clips the part to its cell of the atlas (the atlas window owns it)
    QPointer<QQuickItem> m_root;
    QSize m_cellSize;
    QRectF m_cellRect;                // where the cell is in the atlas (logical pixels)
    bool m_failed = false;
    bool m_waiting = false;
};
