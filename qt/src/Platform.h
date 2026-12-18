#pragma once

#include <QColor>
#include <QObject>
#include <QQmlEngine>
#include <QQuickWindow>

// То, что зависит от системы: цвет заголовка окна, запуск при входе, проводник, буфер обмена.
class Platform : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON
    // Запущено при входе в систему: окно не показывать, программа ждёт в трее.
    Q_PROPERTY(bool startHidden READ startHidden CONSTANT)

public:
    explicit Platform(QObject *parent = nullptr) : QObject(parent) {}

    bool startHidden() const;
    // Windows - раздел Run реестра, Linux - ~/.config/autostart; запуск сразу в трей.
    Q_INVOKABLE bool launchAtLogin() const;
    Q_INVOKABLE bool setLaunchAtLogin(bool on) const;
    Q_INVOKABLE void openFolder(const QString &path) const;
    // Проводник с выделенным файлом; на Linux - его папка.
    Q_INVOKABLE void showFile(const QString &path) const;
    Q_INVOKABLE void copy(const QString &text) const;
    // "820 МБ", "1,4 ГБ" - как в проводнике, по 1024.
    Q_INVOKABLE QString bytes(double n) const;
    Q_INVOKABLE QString nativePath(const QUrl &url) const;
    // true только в первый раз для этого ключа: подсказки, которые показываются однажды.
    Q_INVOKABLE bool once(const QString &key) const;

    // Windows 11: заголовок окна в цвет боковой панели; в Windows 10 и других системах ничего не делает.
    Q_INVOKABLE void caption(QQuickWindow *window, const QColor &background, const QColor &text, bool dark);
    Q_INVOKABLE QString localFile(const QUrl &url) const { return url.toLocalFile(); }
    Q_INVOKABLE QString when(const QString &iso) const;
    Q_INVOKABLE QString day(const QString &iso) const;
    Q_INVOKABLE QString span(double seconds) const;
    Q_INVOKABLE QString clock(double seconds) const;
    Q_INVOKABLE QString ago(const QString &iso) const;
    Q_INVOKABLE QString count(int n, const QString &one, const QString &few, const QString &many) const;
};
