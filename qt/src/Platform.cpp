#include "Platform.h"

#include "Words.h"

#include <QClipboard>
#include <QCoreApplication>
#include <QDesktopServices>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QGuiApplication>
#include <QLocale>
#include <QProcess>
#include <QSettings>
#include <QStandardPaths>
#include <QUrl>

#ifdef Q_OS_WIN
#define NOMINMAX
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <dwmapi.h>
#endif

void Platform::caption(QQuickWindow *window, const QColor &background, const QColor &text, bool dark)
{
#ifdef Q_OS_WIN
    if (!window)
        return;
    // Номера атрибутов из dwmapi.h Windows 11 SDK: в старых SDK их нет, а старые системы их просто пропустят.
    enum { DarkMode = 20, CaptionColor = 35, TextColor = 36 };
    const HWND h = reinterpret_cast<HWND>(window->winId());
    const BOOL d = dark;
    DwmSetWindowAttribute(h, DarkMode, &d, sizeof d);
    const COLORREF bg = RGB(background.red(), background.green(), background.blue());
    DwmSetWindowAttribute(h, CaptionColor, &bg, sizeof bg);
    const COLORREF fg = RGB(text.red(), text.green(), text.blue());
    DwmSetWindowAttribute(h, TextColor, &fg, sizeof fg);
#else
    Q_UNUSED(window)
    Q_UNUSED(background)
    Q_UNUSED(text)
    Q_UNUSED(dark)
#endif
}

QString Platform::when(const QString &iso) const { return Words::when(Words::date(iso)); }
QString Platform::day(const QString &iso) const { return Words::day(Words::date(iso)); }
QString Platform::span(double seconds) const { return Words::span(seconds); }
QString Platform::clock(double seconds) const { return Words::clock(seconds); }
QString Platform::count(int n, const QString &one, const QString &few, const QString &many) const { return Words::count(n, one, few, many); }
QString Platform::ago(const QString &iso) const { return Words::ago(Words::date(iso)); }

namespace {

QString launchCommand()
{
    return "\"" + QDir::toNativeSeparators(QCoreApplication::applicationFilePath()) + "\" --hidden";
}

#ifdef Q_OS_WIN
const QString runKey = "HKEY_CURRENT_USER\\Software\\Microsoft\\Windows\\CurrentVersion\\Run";
const QString runName = "Simple Talk";
#else
QString autostartFile()
{
    return QStandardPaths::writableLocation(QStandardPaths::GenericConfigLocation) + "/autostart/simple-talk.desktop";
}
#endif

}

bool Platform::startHidden() const
{
    return QCoreApplication::arguments().contains("--hidden");
}

bool Platform::launchAtLogin() const
{
#ifdef Q_OS_WIN
    QSettings run(runKey, QSettings::NativeFormat);
    if (!run.contains(runName))
        return false;
    // Папку программы перенесли - запуск должен вести на новое место.
    if (run.value(runName).toString() != launchCommand())
        run.setValue(runName, launchCommand());
    return true;
#else
    return QFile::exists(autostartFile());
#endif
}

bool Platform::setLaunchAtLogin(bool on) const
{
#ifdef Q_OS_WIN
    QSettings run(runKey, QSettings::NativeFormat);
    if (on)
        run.setValue(runName, launchCommand());
    else
        run.remove(runName);
    run.sync();
    return run.status() == QSettings::NoError;
#else
    const QString file = autostartFile();
    if (!on)
        return QFile::remove(file) || !QFile::exists(file);
    QDir().mkpath(QFileInfo(file).path());
    QFile f(file);
    if (!f.open(QIODevice::WriteOnly | QIODevice::Truncate))
        return false;
    f.write(QString("[Desktop Entry]\nType=Application\nName=Simple Talk\nExec=%1\nIcon=simple-talk\nTerminal=false\n"
                    "X-GNOME-Autostart-enabled=true\n").arg(launchCommand()).toUtf8());
    return true;
#endif
}

void Platform::openFolder(const QString &path) const
{
    QDesktopServices::openUrl(QUrl::fromLocalFile(path));
}

void Platform::showFile(const QString &path) const
{
#ifdef Q_OS_WIN
    QProcess::startDetached("explorer.exe", {"/select," + QDir::toNativeSeparators(path)});
#else
    openFolder(QFileInfo(path).path());
#endif
}

void Platform::copy(const QString &text) const
{
    QGuiApplication::clipboard()->setText(text);
}

QString Platform::bytes(double n) const
{
    static const char *units[] = {"Б", "КБ", "МБ", "ГБ", "ТБ"};
    int i = 0;
    while (n >= 1024 && i < 4) {
        n /= 1024;
        i++;
    }
    return QLocale(QLocale::Russian).toString(n, 'f', i > 0 && n < 10 ? 1 : 0) + " " + QString::fromUtf8(units[i]);
}

QString Platform::nativePath(const QUrl &url) const
{
    return QDir::toNativeSeparators(url.toLocalFile());
}

bool Platform::once(const QString &key) const
{
    QSettings s;
    if (s.value("once/" + key).toBool())
        return false;
    s.setValue("once/" + key, true);
    return true;
}
