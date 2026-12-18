#pragma once

#include <QElapsedTimer>
#include <QJSValue>
#include <QJsonDocument>
#include <QJsonObject>
#include <QNetworkAccessManager>
#include <QObject>
#include <QQmlEngine>
#include <QUrl>
#include <functional>

// Связь с движком: адрес и токен из api.json в папке данных, изменения - поток /events.
// Движка нет - окно запускает его само, с пониженным приоритетом и --parent, чтобы он закрылся вместе с окном.
class Api : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON
    Q_PROPERTY(bool ready READ ready NOTIFY readyChanged)
    Q_PROPERTY(QString problem READ problem NOTIFY readyChanged)
    Q_PROPERTY(bool canRecord READ canRecord NOTIFY readyChanged)
    Q_PROPERTY(bool detects READ detects NOTIFY readyChanged)
    Q_PROPERTY(QString version READ version NOTIFY readyChanged)
    Q_PROPERTY(bool installed READ installed NOTIFY statusChanged)
    // Помощник включён и готов писать; helperState - ход загрузки модели или почему не готов.
    Q_PROPERTY(bool helper READ helper NOTIFY statusChanged)
    Q_PROPERTY(QString helperState READ helperState NOTIFY statusChanged)

public:
    bool helper() const { return m_helper; }
    QString helperState() const { return m_helperState; }
    using Reply = std::function<void(bool ok, const QJsonDocument &body)>;

    static Api *instance();
    static Api *create(QQmlEngine *, QJSEngine *);

    bool ready() const { return m_ready; }
    QString problem() const { return m_problem; }
    bool canRecord() const { return m_canRecord; }
    bool detects() const { return m_detects; }
    QString version() const { return m_version; }
    bool installed() const { return m_installed; }

    // done получает пустой документ, если движок не ответил.
    void get(const QString &path, QObject *context, std::function<void(const QJsonDocument &)> done);
    // ok - ответ 2xx; при ошибке в body движок кладёт {"error": "..."}.
    void send(const QByteArray &method, const QString &path, const QJsonObject &body, QObject *context, Reply done = {});
    void download(const QString &path, const QString &file, QObject *context, std::function<void(bool ok)> done);
    Q_INVOKABLE void call(const QString &method, const QString &path, const QVariantMap &body = {}, const QJSValue &done = {});
    // Перечитать /status: после установки моделей.
    Q_INVOKABLE void refreshStatus();
    static QString dataDir();
    static QString error(const QJsonDocument &body);

signals:
    void readyChanged();
    void statusChanged();
    void changed(const QJsonObject &event);

private:
    explicit Api(QObject *parent = nullptr);
    void connectToEngine();
    void startEngine();
    void retry(const QString &problem);
    void listen();
    QNetworkRequest request(const QString &path) const;
    void takeStatus(const QJsonObject &status);

    QNetworkAccessManager m_net;
    QUrl m_base;
    QByteArray m_token;
    bool m_ready = false;
    QString m_problem;
    // До ответа движка - по системе, чтобы кнопка записи не появлялась и не пропадала при запуске.
#ifdef Q_OS_LINUX
    bool m_canRecord = false;
#else
    bool m_canRecord = true;
#endif
    bool m_detects = false;
    QString m_version;
    bool m_installed = true;
    bool m_helper = false;
    QString m_helperState;
    QByteArray m_events;
    QElapsedTimer m_started;
    QJSEngine *m_js = nullptr;
};
