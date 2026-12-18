#pragma once

#include <QElapsedTimer>
#include <QMutex>
#include <QObject>
#include <QQmlEngine>
#include <QQuickWindow>

// Замер окна: старт, память, плавность кадров. Включается SIMPLE_TALK_PROBE=<файл для итогов>.
class Probe : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON
    Q_PROPERTY(bool enabled READ enabled CONSTANT)

public:
    static void markStart();
    static Probe *create(QQmlEngine *, QJSEngine *);

    bool enabled() const;
    Q_INVOKABLE void watch(QQuickWindow *window);
    Q_INVOKABLE void mark(const QString &name);
    Q_INVOKABLE void framesStart();
    Q_INVOKABLE void framesStop(const QString &name);
    Q_INVOKABLE void finish();

private:
    explicit Probe(QObject *parent = nullptr);
    void line(const QString &text);
    static QString memory();

    QStringList m_lines;
    QMutex m_lock;
    QList<qint64> m_frames;
    bool m_recording = false;
    bool m_first = false;
};
