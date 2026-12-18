#include "Api.h"
#include "Probe.h"

#include <QApplication>
#include <QCryptographicHash>
#include <QFileInfo>
#include <QFontDatabase>
#include <QIcon>
#include <QStyleHints>
#include <QLibraryInfo>
#include <QLocalServer>
#include <QLocalSocket>
#include <QQmlApplicationEngine>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QSystemTrayIcon>
#include <QTranslator>

#include <algorithm>

#ifdef Q_OS_WIN
#define NOMINMAX
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#endif

namespace {

// Канал к уже запущенной программе: одна папка данных - одна программа.
QString channel()
{
    return "simple-talk-" + QCryptographicHash::hash(Api::dataDir().toUtf8(), QCryptographicHash::Sha1).toHex().left(12);
}

// Команда запущенной программе: show - поднять окно, quit - закрыть. false - программа не запущена.
bool tell(const QByteArray &command)
{
    QLocalSocket other;
    other.connectToServer(channel());
    if (!other.waitForConnected(500))
        return false;
#ifdef Q_OS_WIN
    AllowSetForegroundWindow(ASFW_ANY);
#endif
    other.write(command);
    other.waitForBytesWritten(500);
    return true;
}

}

int main(int argc, char *argv[])
{
    Probe::markStart();
    // --quit закрывает программу в трее: окно не нужно, поэтому и экран тоже (скрипт, ssh).
    if (std::any_of(argv + 1, argv + argc, [](const char *a) { return qstrcmp(a, "--quit") == 0; })) {
        QCoreApplication core(argc, argv);
        tell("quit");
        return 0;
    }
    QApplication app(argc, argv);
    // Файлы из "Открыть с помощью": в очередь на расшифровку.
    QStringList files;
    for (const QString &a : app.arguments().mid(1))
        if (!a.startsWith("--") && QFileInfo(a).isFile())
            files << QFileInfo(a).absoluteFilePath();
    app.setApplicationName("Simple Talk");
    app.setOrganizationName("Simple Talk");
    // Связь окна с simple-talk.desktop: по нему Wayland показывает значок в панели.
    app.setDesktopFileName("simple-talk");
#ifndef Q_OS_WIN
    app.setWindowIcon(QIcon(":/res/simple-talk.png"));
#endif

    // Второй запуск только поднимает уже открытое окно и отдаёт ему файлы.
    if (tell(files.isEmpty() ? QByteArray("show") : ("add\n" + files.join('\n')).toUtf8()))
        return 0;
    const QString name = channel();
    // Окно уходит в трей, программу закрывает "Выйти" в меню значка; без трея - как обычно, вместе с окном.
    app.setQuitOnLastWindowClosed(!QSystemTrayIcon::isSystemTrayAvailable());
    QLocalServer::removeServer(name);
    QLocalServer server;
    server.listen(name);

#ifdef Q_OS_WIN
    QQuickStyle::setStyle("FluentWinUI3");
    // Шрифт отрисовки Windows: мелкий текст чётче, чем у масштабируемых глифов Qt.
    QQuickWindow::setTextRenderType(QQuickWindow::NativeTextRendering);
#else
    QQuickStyle::setStyle("Fusion");
#endif
    // Для проверки тёмной темы, не трогая настройки системы.
    if (qEnvironmentVariableIsSet("SIMPLE_TALK_DARK"))
        app.styleHints()->setColorScheme(Qt::ColorScheme::Dark);
    QTranslator qt;
    if (qt.load(QLocale("ru"), "qt", "_", QCoreApplication::applicationDirPath() + "/translations")
        || qt.load(QLocale("ru"), "qt", "_", QLibraryInfo::path(QLibraryInfo::TranslationsPath)))
        app.installTranslator(&qt);
    QFontDatabase::addApplicationFont(":/fonts/PT_Serif-Web-Regular.ttf");
    QFontDatabase::addApplicationFont(":/fonts/PT_Serif-Web-Bold.ttf");
#ifndef Q_OS_WIN
    QFontDatabase::addApplicationFont(":/res/icons.ttf");
#endif

    QQmlApplicationEngine engine;
    QObject::connect(&engine, &QQmlApplicationEngine::objectCreationFailed, &app,
                     [] { QCoreApplication::exit(1); }, Qt::QueuedConnection);
    engine.loadFromModule("SimpleTalk", "Main");
    const auto addFiles = [&engine](const QStringList &paths) {
        QVariantList urls;
        for (const QString &p : paths)
            urls << QUrl::fromLocalFile(p);
        if (QObject *root = engine.rootObjects().value(0))
            QMetaObject::invokeMethod(root, "addFiles", Q_ARG(QVariant, QVariant(urls)));
    };
    if (!files.isEmpty())
        addFiles(files);

    QObject::connect(&server, &QLocalServer::newConnection, &app, [&] {
        QLocalSocket *other = server.nextPendingConnection();
        QObject::connect(other, &QLocalSocket::disconnected, other, &QObject::deleteLater);
        QObject::connect(other, &QLocalSocket::readyRead, &app, [&engine, other, addFiles] {
            const QByteArray message = other->readAll();
            if (message.startsWith("quit"))
                return QCoreApplication::quit();
            if (message.startsWith("add\n"))
                addFiles(QString::fromUtf8(message.mid(4)).split('\n', Qt::SkipEmptyParts));
            if (auto *window = qobject_cast<QQuickWindow *>(engine.rootObjects().value(0))) {
                if (window->visibility() == QWindow::Minimized)
                    window->showNormal();
                window->show();
                window->raise();
                window->requestActivate();
            }
        });
    });
    return app.exec();
}
