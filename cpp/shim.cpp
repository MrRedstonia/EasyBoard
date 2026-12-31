#include <cstdlib>
#ifdef __GLIBC__
#include <malloc.h>
#endif
#include <QApplication>
#include <QFontDatabase>
#include <QGuiApplication>
#include <QIcon>
#include <QTimer>
#include <QEventLoop>
#include <QQuickWindow>
#include <QQuickItem>
#include <QQmlEngine>
#include <QQmlContext>
#include <QTranslator>
#include <QThread>
#include <thread>
#include <QProcess>
#include <QJsonDocument>
#include <QJsonObject>
#include <QHash>
#include <QLocale>
#include <QCoreApplication>
#include <QMouseEvent>
#include <QDateTime>
#include <QCursor>
#include <QPixmap>
#include <QPainter>
#include <QString>
#include <QSettings>
#include <QStyleHints>
#include <QPalette>
#include <QWindow>
#include <QQuickStyle>
#include <QByteArray>
#include <QClipboard>
#include <QMimeData>
#include <QUrl>
#include <QFileInfo>
#include <QFileOpenEvent>
#include <QFileIconProvider>
#include <cstring>
#include <QImage>
#include <QImageReader>
#include <QDir>
#include <QFile>
#ifdef Q_OS_WIN
#include <windows.h>
#include <objbase.h>
#include <wincodec.h>
#include <dwmapi.h>
#pragma comment(lib, "dwmapi.lib")
#pragma comment(lib, "windowscodecs.lib")
#pragma comment(lib, "ole32.lib")
#endif
#ifdef Q_OS_MACOS
#include <ImageIO/ImageIO.h>
#endif

// Qt.labs.platform falls back to QWidget-based menus / tray icons on some Linux
// desktops, which requires a real QApplication (not just QGuiApplication).
static int g_argc = 1;
static char g_arg0[] = "easyboard";
static char *g_argv[] = {g_arg0, nullptr};
static QApplication *g_app = nullptr;

extern "C" void easyboard_theme_file_opened(const char *path);

// Clicking anywhere outside a text field takes the keyboard focus away from it.
class FocusFilter : public QObject {
public:
    using QObject::QObject;
    bool eventFilter(QObject *o, QEvent *e) override {
        // the system asks us to open a file (macOS: double click on a .ebtheme in Finder, also while we are running)
        if (e->type() == QEvent::FileOpen) {
            const QByteArray f = static_cast<QFileOpenEvent *>(e)->file().toUtf8();
            if (!f.isEmpty())
                easyboard_theme_file_opened(f.constData());
            return true;
        }
        // a window that is closed to the tray gives its graphics memory back (it is made again when it opens)
        if (e->type() == QEvent::Show) {
            if (auto *w = qobject_cast<QQuickWindow *>(o)) {
                w->setPersistentGraphics(false);
                w->setPersistentSceneGraph(false);
            }
            return false;
        }
        if (e->type() != QEvent::MouseButtonPress)
            return false;
        auto *w = qobject_cast<QQuickWindow *>(o);
        if (!w)
            return false;
        QQuickItem *f = w->activeFocusItem();
        if (!f || f->metaObject()->indexOfProperty("cursorPosition") < 0)
            return false;
        const auto *me = static_cast<QMouseEvent *>(e);
        if (!f->contains(f->mapFromScene(me->position()))) {
            f->setFocus(false, Qt::MouseFocusReason);
            w->contentItem()->forceActiveFocus(Qt::MouseFocusReason);
        }
        return false;
    }
};

extern "C" void easyboard_heartbeat();
extern "C" void easyboard_log_line(const char *line);
extern "C" void easyboard_crash_test_panic();

// Qt's own warnings (QML errors ...) go into the crash report's log too
static QtMessageHandler g_previousMessageHandler = nullptr;
static void messageHandler(QtMsgType type, const QMessageLogContext &context, const QString &msg) {
    if (type != QtDebugMsg)
        easyboard_log_line(("[Qt] " + msg).toUtf8().constData());
    if (g_previousMessageHandler)
        g_previousMessageHandler(type, context, msg);
}

// (for EASYBOARD_CRASH_TEST=overflow)
static int __attribute__((noinline)) recurse(volatile int n) {
    volatile char pad[512];
    pad[0] = char(n);
    return n < 0 ? 0 : recurse(n + 1) + pad[0];
}

// (for EASYBOARD_CRASH_TEST=procs) the main thread starts 2000 processes at once and waits for all of them
static void spawnMany() {
    QList<QProcess *> all;
    for (int i = 0; i < 2000; ++i) {
        auto *p = new QProcess;
        p->start("sleep", {"2"});
        all << p;
    }
    for (auto *p : all) {
        p->waitForFinished(-1);
        delete p;
    }
}

extern "C" void easyboard_create_app() {
    static bool made = false;    // the window that shows a migration needs the app before the rest of the start
    if (made)
        return;
    made = true;
    // Rust's std::env::set_var does not reach the C runtime copy Qt reads on
    // Windows, so the style and platform options are set here instead.
    if (!qEnvironmentVariableIsSet("QT_QUICK_CONTROLS_STYLE"))
        qputenv("QT_QUICK_CONTROLS_STYLE", "Fusion");
#ifdef _WIN32
    if (!qEnvironmentVariableIsSet("QT_QPA_PLATFORM"))
        qputenv("QT_QPA_PLATFORM", "windows:darkmode=2");
    // Windows usually runs at 125-150% display scaling, which makes the app look noticeably bigger than
    // on Linux: draw it at 90% of that (unless the user set a scale factor themselves).
    if (!qEnvironmentVariableIsSet("QT_SCALE_FACTOR"))
        qputenv("QT_SCALE_FACTOR", "0.9");
#endif
    if (!qEnvironmentVariableIsSet("QT_LOGGING_RULES"))
        qputenv("QT_LOGGING_RULES", "qt.qpa.wayland.warning=false");
#ifdef __GLIBC__
    // Every thread gets its own malloc arena by default, and memory freed in one stays reserved for that
    // thread: with the audio, decoding and UI threads that adds up. Two arenas, and memory that is free is
    // handed back to the system every so often.
    mallopt(M_ARENA_MAX, 2);
#endif
    if (!g_app)
        g_app = new QApplication(g_argc, g_argv);
#ifdef __GLIBC__
    {
        auto *trim = new QTimer(g_app);
        trim->setInterval(15000);
        QObject::connect(trim, &QTimer::timeout, [] { malloc_trim(0); });
        trim->start();
        QTimer::singleShot(4000, g_app, [] { malloc_trim(0); });
    }
#endif
    // an alpha channel in the window surface, so the window can have rounded (see-through) corners
    QQuickWindow::setDefaultAlphaBuffer(true);
    QQuickStyle::setStyle(QStringLiteral("Fusion"));
    g_app->installEventFilter(new FocusFilter(g_app));
    g_previousMessageHandler = qInstallMessageHandler(messageHandler);
    // The window tells the crash watchdog it is alive twice a second (src/crash.rs).
    auto *beat = new QTimer(g_app);
    beat->setInterval(500);
    QObject::connect(beat, &QTimer::timeout, [] { easyboard_heartbeat(); });
    beat->start();
    easyboard_heartbeat();
    // EASYBOARD_CRASH_TEST=hang|segv|abort|panic|thread-segv|overflow|spin|procs: makes the main thread fail 4 seconds from now, to try the crash reports
    const QByteArray test = qgetenv("EASYBOARD_CRASH_TEST");
    if (!test.isEmpty()) {
        QTimer::singleShot(4000, g_app, [test] {
            if (test == "hang") QThread::sleep(60);
            else if (test == "segv") *static_cast<volatile int *>(nullptr) = 1;
            else if (test == "abort") std::abort();
            else if (test == "panic") easyboard_crash_test_panic();
            else if (test == "thread-segv") std::thread([] { *static_cast<volatile int *>(nullptr) = 1; }).detach();
            else if (test == "overflow") recurse(1);
            else if (test == "spin") for (volatile unsigned long i = 0; i < ~0UL; i = i + 1) {}
            else if (test == "procs") spawnMany();
        });
    }
}

// First local file on the clipboard (e.g. copied in a file manager): UTF-8 path, 0 if there is none.
extern "C" int easyboard_clipboard_file(char *buf, int cap) {
    const QMimeData *m = QGuiApplication::clipboard()->mimeData();
    if (!m || !m->hasUrls())
        return 0;
    const auto urls = m->urls();
    for (const QUrl &u : urls) {
        if (!u.isLocalFile())
            continue;
        const QByteArray b = u.toLocalFile().toUtf8();
        if (b.size() < cap) {
            std::memcpy(buf, b.constData(), static_cast<size_t>(b.size()));
            return b.size();
        }
    }
    return 0;
}

extern "C" void easyboard_clipboard_clear() {
    QGuiApplication::clipboard()->clear();
}

// Runs the event loop until `done()` says so, for a window that is shown before the real start.
extern "C" void easyboard_pump_until(bool (*done)()) {
    QEventLoop loop;
    QTimer tick;
    tick.setInterval(40);
    QObject::connect(&tick, &QTimer::timeout, [&] {
        if (done())
            loop.quit();
    });
    tick.start();
    loop.exec();
}

extern "C" int easyboard_exec() {
    return QApplication::exec();
}

// Ends the event loop: easyboard_exec() returns and everything closes in order on the right threads
// (ending the process from inside the event handling made Qt complain while tearing down).
extern "C" void easyboard_quit_app() {
    QMetaObject::invokeMethod(qApp, []() { QCoreApplication::quit(); }, Qt::QueuedConnection);
}

extern "C" void easyboard_set_window_icon(const char *path) {
    QGuiApplication::setWindowIcon(QIcon(QString::fromUtf8(path)));
}

// Registers a font from the bytes of its file.
extern "C" void easyboard_add_font(const unsigned char *data, unsigned long len) {
    QFontDatabase::addApplicationFontFromData(QByteArray(reinterpret_cast<const char *>(data), qsizetype(len)));
}

// Translates a text of the Rust side (context "Rust") into `buf` (UTF-8, as long as it fits); the source text itself
// when there is no translation. Returns the length.
extern "C" int easyboard_translate(const char *source, char *buf, int cap) {
    const QByteArray b = QCoreApplication::translate("Rust", source).toUtf8();
    const int n = qMin(int(b.size()), cap - 1);
    memcpy(buf, b.constData(), size_t(n));
    buf[n] = 0;
    return n;
}

// Texts from JSON ({"English text": "translation"}, made by the Rust side from lang/<locale>.json): every context, and
// a text that isn't in it is left to the next translator.
class FileTranslator : public QTranslator {
public:
    bool loadJson(const QByteArray &json) {
        QJsonParseError err;
        const QJsonDocument doc = QJsonDocument::fromJson(json, &err);
        if (err.error != QJsonParseError::NoError || !doc.isObject()) return false;
        const QJsonObject o = doc.object();
        for (auto it = o.begin(); it != o.end(); ++it)
            if (it.value().isString() && !it.value().toString().isEmpty())
                map.insert(it.key().toUtf8(), it.value().toString());
        return !map.isEmpty();
    }
    QString translate(const char *, const char *source, const char *, int) const override {
        return map.value(QByteArray(source));
    }
    bool isEmpty() const override { return map.isEmpty(); }
private:
    QHash<QByteArray, QString> map;
};

// Installs the built-in texts of the language and, over them, the user's (JSON, or null = none: English), then has the QML
// engine re-read all its texts.
extern "C" void easyboard_set_translation(const char *builtin_json, const char *user_json) {
    static FileTranslator *installed[2] = {nullptr, nullptr};
    const char *json[2] = {builtin_json, user_json};
    for (FileTranslator *&t : installed) {
        if (t) {
            QCoreApplication::removeTranslator(t);
            delete t;
            t = nullptr;
        }
    }
    // (the user's last: Qt asks the translator installed last first)
    for (int i = 0; i < 2; i++) {
        if (!json[i] || !*json[i]) continue;
        auto *t = new FileTranslator;
        if (t->loadJson(QByteArray(json[i]))) {
            QCoreApplication::installTranslator(t);
            installed[i] = t;
        } else {
            delete t;
        }
    }
    for (QWindow *w : QGuiApplication::allWindows()) {
        if (QQmlContext *ctx = QQmlEngine::contextForObject(w)) {
            ctx->engine()->retranslate();
            break;
        }
    }
}

// The system's language and region, like "de_DE".
extern "C" int easyboard_system_locale(char *buf, int cap) {
    const QByteArray b = QLocale::system().name().toUtf8();
    const int n = qMin(int(b.size()), cap - 1);
    memcpy(buf, b.constData(), size_t(n));
    buf[n] = 0;
    return n;
}

// The system's window title font as "family|point size|weight|pixel size".
extern "C" int easyboard_title_font(char *buf, int cap) {
    const QFont f = QFontDatabase::systemFont(QFontDatabase::TitleFont);
    const QByteArray b = QStringLiteral("%1|%2|%3|%4").arg(f.family()).arg(f.pointSizeF()).arg(int(f.weight())).arg(f.pixelSize()).toUtf8();
    const int n = qMin(int(b.size()), cap - 1);
    memcpy(buf, b.constData(), size_t(n));
    buf[n] = 0;
    return n;
}

// The system's normal text font as "family|point size|pixel size" (the Legacy theme's font).
extern "C" int easyboard_system_font(char *buf, int cap) {
    const QFont f = QFontDatabase::systemFont(QFontDatabase::GeneralFont);
    const QByteArray b = QStringLiteral("%1|%2|%3").arg(f.family()).arg(f.pointSizeF()).arg(f.pixelSize()).toUtf8();
    const int n = qMin(int(b.size()), cap - 1);
    memcpy(buf, b.constData(), size_t(n));
    buf[n] = 0;
    return n;
}

// The fonts to try, in order, for the characters of a script (an empty list: only the system's): "cyrillic", "han",
// "hiragana", "katakana" or "hangul"; `families` are separated by '|'.
extern "C" void easyboard_set_script_fallback(const char *script, const char *families) {
    static const QHash<QString, QChar::Script> scripts = {
        {"cyrillic", QChar::Script_Cyrillic}, {"han", QChar::Script_Han}, {"hiragana", QChar::Script_Hiragana},
        {"katakana", QChar::Script_Katakana}, {"hangul", QChar::Script_Hangul}};
    const auto it = scripts.constFind(QString::fromUtf8(script));
    if (it == scripts.constEnd())
        return;
    QStringList list = QString::fromUtf8(families).split('|', Qt::SkipEmptyParts);
    QFontDatabase::setApplicationFallbackFontFamilies(it.value(), list);
}

// Sets the font of all text: the system size plus 1 px, since the bundled font runs small.
extern "C" void easyboard_set_app_font(const char *family) {
    QFont f = QGuiApplication::font();
    f.setFamily(QString::fromUtf8(family));
    if (f.pointSizeF() > 0)
        f.setPointSizeF(f.pointSizeF() + 0.75);
    else if (f.pixelSize() > 0)
        f.setPixelSize(f.pixelSize() + 1);
    QGuiApplication::setFont(f);
}

extern "C" void easyboard_set_window_icon_data(const unsigned char *data, unsigned long len) {
    QPixmap src;
    if (!src.loadFromData(data, static_cast<uint>(len)) || src.isNull())
        return;
#ifdef Q_OS_MACOS
    // The Dock shows the picture edge to edge, so it needs the same transparent border Apple's own
    // icons have (the artwork fills roughly 80% of the square).
    {
        const int side = qMax(src.width(), src.height());
        QPixmap padded(side, side);
        padded.fill(Qt::transparent);
        const QPixmap inner = src.scaled(int(side * 0.80), int(side * 0.80), Qt::KeepAspectRatio, Qt::SmoothTransformation);
        QPainter p(&padded);
        p.drawPixmap((side - inner.width()) / 2, (side - inner.height()) / 2, inner);
        p.end();
        src = padded;
    }
#endif
    QIcon icon;
    const int sizes[] = {16, 20, 24, 32, 40, 48, 64, 128, 256};
    for (int s : sizes)
        icon.addPixmap(src.scaled(s, s, Qt::KeepAspectRatio, Qt::SmoothTransformation));
    QGuiApplication::setWindowIcon(icon);
}

extern "C" void easyboard_cursor_pos(int *x, int *y) {
    const QPoint p = QCursor::pos();
    *x = p.x();
    *y = p.y();
}

extern "C" void easyboard_set_quit_on_last_window_closed(bool on) {
    QGuiApplication::setQuitOnLastWindowClosed(on);
}

extern "C" void easyboard_set_app_names() {
    QGuiApplication::setApplicationName(QStringLiteral("EasyBoard"));
    QGuiApplication::setOrganizationName(QStringLiteral("MrRedstonia"));
    QGuiApplication::setApplicationVersion(QStringLiteral("0.2.5"));
    QGuiApplication::setDesktopFileName(QStringLiteral("easyboard"));
}

// ---------------------------------------------------------------------------------------------
// Theme handling. Qt's own dark/light switching is unreliable on Windows, and the user can force
// light/dark in Settings, so EasyBoard builds the palette itself whenever it is needed:
//   Windows: always (system scheme + accent color from the registry)
//   others : only while a light/dark override is set; "follow system" restores the original palette.
// ---------------------------------------------------------------------------------------------
static int g_override = 0;          // 0 = follow system, 1 = dark, 2 = light
static QPalette g_systemPalette;    // the palette the platform gave us at start-up

static bool eb_dark_effective() {
    if (g_override != 0)
        return g_override == 1;
#if QT_VERSION >= QT_VERSION_CHECK(6, 5, 0)
    return QGuiApplication::styleHints()->colorScheme() == Qt::ColorScheme::Dark;
#else
    return false;
#endif
}

static QColor eb_accent() {
#ifdef Q_OS_WIN
    // The user's accent color, stored as 0xAABBGGRR.
    QSettings reg(QStringLiteral("HKEY_CURRENT_USER\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Accent"),
                  QSettings::NativeFormat);
    bool ok = false;
    const uint v = reg.value(QStringLiteral("AccentColorMenu")).toUInt(&ok);
    QColor c = (ok && v != 0) ? QColor(int(v & 0xff), int((v >> 8) & 0xff), int((v >> 16) & 0xff))
                              : QColor(0x00, 0x78, 0xd4);
    // The registry value looks more saturated on screen than the accent Windows itself draws:
    // a little less saturation and more lightness.
    float h, sa, l, al;
    c.getHslF(&h, &sa, &l, &al);
    return QColor::fromHslF(h < 0 ? 0 : h, sa * 0.88f, l + (1.0f - l) * 0.16f, al);
#else
    return g_systemPalette.color(QPalette::Highlight);
#endif
}

static void eb_apply_titlebars() {
#ifdef Q_OS_WIN
    const BOOL dark = eb_dark_effective() ? TRUE : FALSE;
    for (QWindow *w : QGuiApplication::allWindows()) {
        HWND hwnd = reinterpret_cast<HWND>(w->winId());
        if (!hwnd)
            continue;
        DwmSetWindowAttribute(hwnd, 20 /* DWMWA_USE_IMMERSIVE_DARK_MODE */, &dark, sizeof(dark));
    }
#endif
}

static void eb_apply_theme() {
#ifndef Q_OS_WIN
    // Other platforms: the QML layer paints the neutral palette; only the color scheme is forced.
    return;
#endif
    const bool dark = eb_dark_effective();
    const QColor ac = eb_accent();
    QPalette p;
    auto all = [&](QPalette::ColorRole r, const QColor &c) { p.setColor(QPalette::All, r, c); };
    auto dis = [&](QPalette::ColorRole r, const QColor &c) { p.setColor(QPalette::Disabled, r, c); };
    if (dark) {
        all(QPalette::Window, QColor("#202020"));
        all(QPalette::WindowText, QColor("#ffffff"));
        all(QPalette::Base, QColor("#2b2b2b"));
        all(QPalette::AlternateBase, QColor("#323232"));
        all(QPalette::Text, QColor("#ffffff"));
        all(QPalette::Button, QColor("#2d2d2d"));
        all(QPalette::ButtonText, QColor("#ffffff"));
        all(QPalette::BrightText, QColor("#ffffff"));
        all(QPalette::Light, QColor("#404040"));
        all(QPalette::Midlight, QColor("#353535"));
        all(QPalette::Mid, QColor("#4a4a4a"));
        all(QPalette::Dark, QColor("#151515"));
        all(QPalette::Shadow, QColor("#000000"));
        all(QPalette::ToolTipBase, QColor("#2b2b2b"));
        all(QPalette::ToolTipText, QColor("#ffffff"));
        all(QPalette::PlaceholderText, QColor(255, 255, 255, 110));
        dis(QPalette::WindowText, QColor("#808080"));
        dis(QPalette::Text, QColor("#808080"));
        dis(QPalette::ButtonText, QColor("#808080"));
    } else {
        all(QPalette::Window, QColor("#f3f3f3"));
        all(QPalette::WindowText, QColor("#1b1b1b"));
        all(QPalette::Base, QColor("#ffffff"));
        all(QPalette::AlternateBase, QColor("#f7f7f7"));
        all(QPalette::Text, QColor("#1b1b1b"));
        all(QPalette::Button, QColor("#fbfbfb"));
        all(QPalette::ButtonText, QColor("#1b1b1b"));
        all(QPalette::BrightText, QColor("#ffffff"));
        all(QPalette::Light, QColor("#ffffff"));
        all(QPalette::Midlight, QColor("#ececec"));
        all(QPalette::Mid, QColor("#c9c9c9"));
        all(QPalette::Dark, QColor("#a0a0a0"));
        all(QPalette::Shadow, QColor("#707070"));
        all(QPalette::ToolTipBase, QColor("#ffffff"));
        all(QPalette::ToolTipText, QColor("#1b1b1b"));
        all(QPalette::PlaceholderText, QColor(0, 0, 0, 120));
        dis(QPalette::WindowText, QColor("#9a9a9a"));
        dis(QPalette::Text, QColor("#9a9a9a"));
        dis(QPalette::ButtonText, QColor("#9a9a9a"));
    }
    const QColor onAccent = ac.lightnessF() > 0.7 ? QColor("#000000") : QColor("#ffffff");
    all(QPalette::Highlight, ac);
    all(QPalette::HighlightedText, onAccent);
    all(QPalette::Link, ac.lighter(dark ? 140 : 100));
    all(QPalette::LinkVisited, ac);
#if QT_VERSION >= QT_VERSION_CHECK(6, 6, 0)
    all(QPalette::Accent, ac);
#endif
    QGuiApplication::setPalette(p);
    eb_apply_titlebars();
}

// The real system dark/light state, independent of EasyBoard's own override
// (Windows: the taskbar theme, which is what the tray icon sits on).
extern "C" bool easyboard_system_dark() {
    static qint64 last = 0;
    static bool cached = true;
    const qint64 now = QDateTime::currentMSecsSinceEpoch();
    if (now - last < 1000)
        return cached;
    last = now;
#ifdef Q_OS_WIN
    QSettings reg(QStringLiteral("HKEY_CURRENT_USER\\Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"),
                  QSettings::NativeFormat);
    cached = reg.value(QStringLiteral("SystemUsesLightTheme"), 0).toInt() == 0;
#else
    if (g_override == 0) {
#if QT_VERSION >= QT_VERSION_CHECK(6, 5, 0)
        cached = QGuiApplication::styleHints()->colorScheme() == Qt::ColorScheme::Dark;
#endif
    } else {
        cached = g_systemPalette.color(QPalette::Window).lightness() < 128;
    }
#endif
    return cached;
}

extern "C" void easyboard_set_theme(bool follow, bool dark) {
    g_override = follow ? 0 : (dark ? 1 : 2);
#if QT_VERSION >= QT_VERSION_CHECK(6, 8, 0)
    QGuiApplication::styleHints()->setColorScheme(
        follow ? Qt::ColorScheme::Unknown : (dark ? Qt::ColorScheme::Dark : Qt::ColorScheme::Light));
#endif
    eb_apply_theme();
}

extern "C" void easyboard_install_theme() {
    g_systemPalette = QGuiApplication::palette();
    eb_apply_theme();
#ifdef Q_OS_WIN
#if QT_VERSION >= QT_VERSION_CHECK(6, 5, 0)
    QObject::connect(QGuiApplication::styleHints(), &QStyleHints::colorSchemeChanged,
                     QGuiApplication::instance(), [] { eb_apply_theme(); });
#endif
    // Windows has no Qt signal for accent color changes, so check the registry once a second
    // (a single cheap read) and re-apply the palette when it changed, focused or not.
    static QColor last = eb_accent();
    auto *timer = new QTimer(qGuiApp);
    QObject::connect(timer, &QTimer::timeout, qGuiApp, [] {
        const QColor now = eb_accent();
        if (now != last) { last = now; eb_apply_theme(); }
    });
    timer->start(1000);
    // New windows get the right title bar as soon as they receive focus.
    QObject::connect(qGuiApp, &QGuiApplication::focusWindowChanged, qGuiApp,
                     [](QWindow *) { eb_apply_titlebars(); });
#endif
}

extern "C" void easyboard_apply_titlebars() {
    eb_apply_titlebars();
}

// App routing: renders an app's icon to a PNG at `out_path`. `spec` is "theme:<icon name>"
// (Linux icon theme) or "file:<path>" (an icon file, a Windows .exe or a macOS .app bundle).
// Must run on the GUI thread. Returns false when there is no icon.
// Windows hands out a program's icon on a 256 px canvas even when the program only has a small one;
// the small icon then sits in the top-left corner of an otherwise empty picture. Cut such a picture
// down to the icon itself.
static QImage eb_trim_corner_icon(const QImage &src) {
    const QImage img = src.convertToFormat(QImage::Format_ARGB32);
    int maxX = -1, maxY = -1;
    for (int y = 0; y < img.height(); ++y) {
        const QRgb *row = reinterpret_cast<const QRgb *>(img.constScanLine(y));
        for (int x = 0; x < img.width(); ++x)
            if (qAlpha(row[x]) > 8) {
                maxX = qMax(maxX, x);
                maxY = qMax(maxY, y);
            }
    }
    if (maxX < 0)
        return img;
    const int used = qMax(maxX, maxY) + 1;
    for (int size : {16, 20, 24, 32, 40, 48, 64, 96, 128}) {
        if (size >= img.width() || size >= img.height())
            break;
        if (used <= size)
            return img.copy(0, 0, size, size);
    }
    return img;
}

extern "C" bool easyboard_app_icon(const char *spec, const char *out_path) {
    const QString s = QString::fromUtf8(spec);
    QIcon icon;
    if (s.startsWith(QLatin1String("theme:"))) {
        const QString name = s.mid(6);
        icon = QIcon::fromTheme(name);
        if (icon.isNull() && name != name.toLower())
            icon = QIcon::fromTheme(name.toLower());
        if (icon.isNull()) {
            // icons that are only in /usr/share/pixmaps
            for (const char *ext : {".png", ".svg", ".xpm"}) {
                const QString p = QStringLiteral("/usr/share/pixmaps/") + name + QLatin1String(ext);
                if (QFileInfo::exists(p)) { icon = QIcon(p); break; }
            }
        }
    } else if (s.startsWith(QLatin1String("file:"))) {
        const QString path = s.mid(5);
        const QFileInfo fi(path);
        if (!fi.exists())
            return false;
        const QString suffix = fi.suffix().toLower();
        if (fi.isFile() && (suffix == "png" || suffix == "svg" || suffix == "ico" || suffix == "xpm" || suffix == "jpg"))
            icon = QIcon(path);
        else
            icon = QFileIconProvider().icon(fi); // exe resources (Windows), bundle icon (macOS)
    }
    if (icon.isNull())
        return false;
    QImage img = icon.pixmap(QSize(256, 256)).toImage();
    if (img.isNull())
        return false;
    img = eb_trim_corner_icon(img);
    if (img.width() != 64 || img.height() != 64)
        img = img.scaled(64, 64, Qt::KeepAspectRatio, Qt::SmoothTransformation);
    return img.save(QString::fromUtf8(out_path), "PNG");
}

// Forgets every QML file the engine has loaded, so a reinstalled theme's files are read again instead
// of the old copies (same file URL). Call it on the UI thread, before the theme is applied.
extern "C" void easyboard_clear_qml_cache() {
    for (QWindow *w : QGuiApplication::topLevelWindows())
        if (QQmlEngine *e = qmlEngine(w))
            e->clearComponentCache();
}

// Gives back what the UI engine can spare while the window is closed to the tray: collects garbage,
// drops the QML files nothing uses, and hands the freed heap back to the system.
extern "C" void easyboard_release_memory() {
    for (QWindow *w : QGuiApplication::topLevelWindows()) {
        if (auto *q = qobject_cast<QQuickWindow *>(w))
            q->releaseResources();
        if (QQmlEngine *e = qmlEngine(w)) {
            e->collectGarbage();
            e->trimComponentCache();
        }
    }
#ifdef __GLIBC__
    malloc_trim(0);
#endif
}

// Developer aid (EASYBOARD_SCREENSHOT): the main window as a PNG, rendered by Qt (synchronous).
extern "C" bool easyboard_save_screenshot(const char *path) {
    for (QWindow *w : QGuiApplication::topLevelWindows())
        if (auto *q = qobject_cast<QQuickWindow *>(w))
            if (q->isVisible())
                return q->grabWindow().save(QString::fromUtf8(path));
    return false;
}

// Height the window manager adds around EasyBoard's window (title bar + bottom border), so the
// minimum size can count the whole window. 0 while unknown (e.g. before the window is shown).
extern "C" int easyboard_frame_height() {
    for (QWindow *w : QGuiApplication::topLevelWindows()) {
        if (qobject_cast<QQuickWindow *>(w) && w->isVisible()) {
            const QMargins m = w->frameMargins();
            return m.top() + m.bottom();
        }
    }
    return 0;
}

// Themes: gives Qt's application palette the theme's colors ("role=#color;role=#color", see
// Main.qml loadTheme), so menus and pop-ups start out in the theme's colors instead of showing the
// system's for a moment. "" puts the system palette back. File dialogs get the system palette while
// they are open (easyboard_dialog_palette), so the system's own dialogs never wear the theme.
#include <QHash>
static QString g_themeSpec;            // the active theme's palette ("" = none)
static QPalette g_preThemePalette;     // the system palette from before the theme
static bool g_dialogOpen = false;

static void eb_system_palette() {
#ifdef Q_OS_WIN
    eb_apply_theme();
#else
    QGuiApplication::setPalette(QPalette()); // unset: back to the platform's palette, which keeps following it
#endif
}

static void eb_apply_spec() {
    static const QHash<QString, QPalette::ColorRole> roles = {
        {QStringLiteral("window"), QPalette::Window},       {QStringLiteral("windowText"), QPalette::WindowText},
        {QStringLiteral("base"), QPalette::Base},           {QStringLiteral("text"), QPalette::Text},
        {QStringLiteral("button"), QPalette::Button},       {QStringLiteral("buttonText"), QPalette::ButtonText},
        {QStringLiteral("highlight"), QPalette::Highlight}, {QStringLiteral("highlightedText"), QPalette::HighlightedText},
        {QStringLiteral("toolTipBase"), QPalette::ToolTipBase}, {QStringLiteral("toolTipText"), QPalette::ToolTipText},
        {QStringLiteral("link"), QPalette::Link},           {QStringLiteral("linkVisited"), QPalette::LinkVisited},
    };
    QPalette p = g_preThemePalette;
    for (const QString &kv : g_themeSpec.split(QLatin1Char(';'), Qt::SkipEmptyParts)) {
        const int eq = kv.indexOf(QLatin1Char('='));
        if (eq <= 0) continue;
        const auto it = roles.constFind(kv.left(eq));
        const QColor c(kv.mid(eq + 1));
        if (it != roles.constEnd() && c.isValid()) p.setColor(QPalette::All, *it, c);
    }
    QGuiApplication::setPalette(p);
}

extern "C" void easyboard_theme_palette(const char *spec) {
    const QString s = QString::fromUtf8(spec);
    if (g_themeSpec.isEmpty() && !s.isEmpty())
        g_preThemePalette = QGuiApplication::palette();
    g_themeSpec = s;
    if (g_dialogOpen) return;
    if (s.isEmpty()) eb_system_palette();
    else eb_apply_spec();
}

extern "C" void easyboard_dialog_palette(bool open) {
    g_dialogOpen = open;
    if (g_themeSpec.isEmpty()) return;
    if (open) eb_system_palette();
    else eb_apply_spec();
}

// The system accent color as "#rrggbb", also while a theme replaces the app's palette.
extern "C" int easyboard_system_accent(char *buf, int cap) {
#ifdef Q_OS_WIN
    const QColor c = eb_accent();
#else
    const QColor c = (g_themeSpec.isEmpty() ? QGuiApplication::palette() : g_preThemePalette).color(QPalette::Highlight);
#endif
    const QByteArray b = c.name(QColor::HexRgb).toUtf8();
    const int n = qMin(cap - 1, int(b.size()));
    if (n < 0) return 0;
    memcpy(buf, b.constData(), n);
    buf[n] = 0;
    return n;
}

// ---- pictures Qt can't open by itself (WebP, AVIF, HEIC/HEIF without Qt's image-format plugins)

// True when Qt can open the picture as it is.
extern "C" bool easyboard_image_readable(const char *path) {
    QImageReader r(QString::fromUtf8(path));
    r.setDecideFormatFromContent(true);
    return r.canRead();
}

#ifdef Q_OS_WIN
// Windows Imaging Component: WebP is built in, HEIC/HEIF and AVIF work when Windows has the HEIF
// Image Extensions / AV1 Video Extension (Windows 11 usually does).
static bool eb_native_to_png(const QString &src, const QString &dst) {
    const HRESULT init = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    bool ok = false;
    IWICImagingFactory *factory = nullptr;
    if (SUCCEEDED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory)))) {
        const QString native = QDir::toNativeSeparators(src);
        IWICBitmapDecoder *decoder = nullptr;
        if (SUCCEEDED(factory->CreateDecoderFromFilename(reinterpret_cast<LPCWSTR>(native.utf16()), nullptr, GENERIC_READ,
                                                         WICDecodeMetadataCacheOnDemand, &decoder))) {
            IWICBitmapFrameDecode *frame = nullptr;
            if (SUCCEEDED(decoder->GetFrame(0, &frame))) {
                IWICFormatConverter *conv = nullptr;
                if (SUCCEEDED(factory->CreateFormatConverter(&conv))
                    && SUCCEEDED(conv->Initialize(frame, GUID_WICPixelFormat32bppBGRA, WICBitmapDitherTypeNone, nullptr, 0.0,
                                                  WICBitmapPaletteTypeCustom))) {
                    UINT w = 0, h = 0;
                    if (SUCCEEDED(conv->GetSize(&w, &h)) && w > 0 && h > 0) {
                        // 32bppBGRA in memory is exactly QImage's ARGB32 (not premultiplied)
                        QImage img(int(w), int(h), QImage::Format_ARGB32);
                        if (!img.isNull()
                            && SUCCEEDED(conv->CopyPixels(nullptr, UINT(img.bytesPerLine()), UINT(img.sizeInBytes()), img.bits())))
                            ok = img.save(dst, "PNG");
                    }
                }
                if (conv)
                    conv->Release();
                frame->Release();
            }
            decoder->Release();
        }
        factory->Release();
    }
    if (SUCCEEDED(init))
        CoUninitialize();
    return ok;
}
#elif defined(Q_OS_MACOS)
// ImageIO reads WebP, HEIC/HEIF and AVIF (macOS 13+). The picture is turned the way the camera was held.
static bool eb_native_to_png(const QString &src, const QString &dst) {
    const QByteArray s = QFile::encodeName(src), d = QFile::encodeName(dst);
    CFURLRef in = CFURLCreateFromFileSystemRepresentation(nullptr, reinterpret_cast<const UInt8 *>(s.constData()), s.size(), false);
    CFURLRef out = CFURLCreateFromFileSystemRepresentation(nullptr, reinterpret_cast<const UInt8 *>(d.constData()), d.size(), false);
    bool ok = false;
    if (in && out) {
        if (CGImageSourceRef source = CGImageSourceCreateWithURL(in, nullptr)) {
            int maxSize = 8192;
            CFNumberRef max = CFNumberCreate(nullptr, kCFNumberIntType, &maxSize);
            const void *keys[] = { kCGImageSourceCreateThumbnailFromImageAlways, kCGImageSourceCreateThumbnailWithTransform,
                                   kCGImageSourceThumbnailMaxPixelSize };
            const void *values[] = { kCFBooleanTrue, kCFBooleanTrue, max };
            CFDictionaryRef opts = CFDictionaryCreate(nullptr, keys, values, 3, &kCFTypeDictionaryKeyCallBacks,
                                                      &kCFTypeDictionaryValueCallBacks);
            if (CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, 0, opts)) {
                if (CGImageDestinationRef dest = CGImageDestinationCreateWithURL(out, CFSTR("public.png"), 1, nullptr)) {
                    CGImageDestinationAddImage(dest, image, nullptr);
                    ok = CGImageDestinationFinalize(dest);
                    CFRelease(dest);
                }
                CGImageRelease(image);
            }
            CFRelease(opts);
            CFRelease(max);
            CFRelease(source);
        }
    }
    if (in)
        CFRelease(in);
    if (out)
        CFRelease(out);
    return ok;
}
#else
static bool eb_native_to_png(const QString &, const QString &) { return false; }
#endif

// Converts a picture to PNG with the system's own decoder. False when the system can't read it
// (EasyBoard then tries FFmpeg).
extern "C" bool easyboard_image_to_png(const char *src, const char *dst) {
    return eb_native_to_png(QString::fromUtf8(src), QString::fromUtf8(dst));
}

// "Launch on startup" on Windows: the Run key in the registry, written directly (starting reg.exe
// for it could take several seconds).
extern "C" bool easyboard_run_at_login(bool enabled, const char *exe, bool minimized) {
#ifdef Q_OS_WIN
    QSettings run(QStringLiteral("HKEY_CURRENT_USER\\Software\\Microsoft\\Windows\\CurrentVersion\\Run"), QSettings::NativeFormat);
    if (enabled)
        run.setValue(QStringLiteral("EasyBoard"), QLatin1Char('"') + QDir::toNativeSeparators(QString::fromUtf8(exe)) + (minimized ? QStringLiteral("\" -n") : QStringLiteral("\"")));
    else
        run.remove(QStringLiteral("EasyBoard"));
    run.sync();
    return run.status() == QSettings::NoError;
#else
    Q_UNUSED(enabled);
    Q_UNUSED(exe);
    Q_UNUSED(minimized);
    return false;
#endif
}


