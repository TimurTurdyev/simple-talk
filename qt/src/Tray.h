#pragma once

#include <QMenu>
#include <QObject>
#include <QQmlEngine>
#include <QSystemTrayIcon>

// Значок в трее: закрытое окно не закрывает программу - очередь, приём с телефона и запись созвона работают дальше.
// Где трея нет (Linux без панели со значками), окно закрывается вместе с программой, как раньше.
class Tray : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON
    Q_PROPERTY(bool available READ available CONSTANT)
    Q_PROPERTY(bool canRecord READ canRecord WRITE setCanRecord NOTIFY changed)
    Q_PROPERTY(bool recording READ recording WRITE setRecording NOTIFY changed)

public:
    static Tray *create(QQmlEngine *, QJSEngine *);

    bool available() const { return m_available; }
    bool canRecord() const { return m_canRecord; }
    void setCanRecord(bool on);
    bool recording() const { return m_recording; }
    void setRecording(bool on);

    Q_INVOKABLE void notify(const QString &title, const QString &text);

signals:
    void changed();
    void openRequested();
    void recordRequested();
    void quitRequested();

private:
    explicit Tray(QObject *parent = nullptr);
    void update();

    QSystemTrayIcon m_icon;
    QMenu m_menu;
    QAction *m_record = nullptr;
    bool m_available = false;
    bool m_canRecord = false;
    bool m_recording = false;
};
