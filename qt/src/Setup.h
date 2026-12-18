#pragma once

#include <QObject>
#include <QQmlEngine>
#include <QTimer>

// Компоненты для расшифровки: есть ли, и скачивание по кнопке.
class Setup : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    Q_PROPERTY(bool known READ known NOTIFY changed)
    Q_PROPERTY(bool ready READ ready NOTIFY changed)
    Q_PROPERTY(bool running READ running NOTIFY changed)
    Q_PROPERTY(QString line READ line NOTIFY changed)
    Q_PROPERTY(QString problem READ problem NOTIFY changed)

public:
    explicit Setup(QObject *parent = nullptr);

    bool known() const { return m_known; }
    bool ready() const { return m_ready; }
    bool running() const { return m_running; }
    QString line() const { return m_line; }
    QString problem() const { return m_problem; }

    Q_INVOKABLE void start();

signals:
    void changed();

private:
    void refresh();

    bool m_known = false;
    bool m_ready = true;
    bool m_running = false;
    QString m_line, m_problem;
    QTimer m_poll;
};
