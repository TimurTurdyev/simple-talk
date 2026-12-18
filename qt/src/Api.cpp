#include "Api.h"

#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QNetworkProxy>
#include <QNetworkReply>
#include <QProcess>
#include <QSaveFile>
#include <QStandardPaths>
#include <QTimer>

#ifdef Q_OS_WIN
#define NOMINMAX
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#else
#include <sys/resource.h>
#endif

Api *Api::instance()
{
    static Api *api = new Api;
    return api;
}

Api *Api::create(QQmlEngine *, QJSEngine *js)
{
    QJSEngine::setObjectOwnership(instance(), QJSEngine::CppOwnership);
    instance()->m_js = js;
    return instance();
}

void Api::call(const QString &method, const QString &path, const QVariantMap &body, const QJSValue &done)
{
    auto finish = [this, done](bool ok, const QJsonDocument &doc) {
        if (done.isCallable() && m_js)
            QJSValue(done).call({QJSValue(ok), m_js->toScriptValue(doc.toVariant())});
    };
    if (method == "GET")
        get(path, this, [finish](const QJsonDocument &doc) { finish(!doc.isNull(), doc); });
    else
        send(method.toUtf8(), path, QJsonObject::fromVariantMap(body), this, finish);
}

Api::Api(QObject *parent) : QObject(parent)
{
    // Системный прокси не должен перехватывать 127.0.0.1.
    m_net.setProxy(QNetworkProxy::NoProxy);
    QTimer::singleShot(0, this, &Api::connectToEngine);
}

QString Api::dataDir()
{
    const QString custom = qEnvironmentVariable("SIMPLE_TALK_DATA");
    if (!custom.isEmpty())
        return custom;
#ifdef Q_OS_WIN
    return qEnvironmentVariable("LOCALAPPDATA") + "/simple-talk";
#else
    return QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation) + "/simple-talk";
#endif
}

QString Api::error(const QJsonDocument &body)
{
    const QString text = body.object().value("error").toString();
    return text.isEmpty() ? QStringLiteral("движок не ответил") : text;
}

QNetworkRequest Api::request(const QString &path) const
{
    QNetworkRequest req(m_base.resolved(QUrl(path)));
    req.setRawHeader("Authorization", "Bearer " + m_token);
    return req;
}

void Api::get(const QString &path, QObject *context, std::function<void(const QJsonDocument &)> done)
{
    QNetworkReply *reply = m_net.get(request(path));
    connect(reply, &QNetworkReply::finished, reply, &QObject::deleteLater);
    connect(reply, &QNetworkReply::finished, context, [reply, done] {
        done(reply->error() == QNetworkReply::NoError ? QJsonDocument::fromJson(reply->readAll()) : QJsonDocument());
    });
}

void Api::send(const QByteArray &method, const QString &path, const QJsonObject &body, QObject *context, Reply done)
{
    QNetworkRequest req = request(path);
    req.setHeader(QNetworkRequest::ContentTypeHeader, "application/json");
    QNetworkReply *reply = m_net.sendCustomRequest(req, method, QJsonDocument(body).toJson(QJsonDocument::Compact));
    connect(reply, &QNetworkReply::finished, reply, &QObject::deleteLater);
    connect(reply, &QNetworkReply::finished, context, [reply, done] {
        if (done)
            done(reply->error() == QNetworkReply::NoError, QJsonDocument::fromJson(reply->readAll()));
    });
}

void Api::download(const QString &path, const QString &file, QObject *context, std::function<void(bool ok)> done)
{
    QNetworkReply *reply = m_net.get(request(path));
    connect(reply, &QNetworkReply::finished, reply, &QObject::deleteLater);
    connect(reply, &QNetworkReply::finished, context, [reply, file, done] {
        bool ok = reply->error() == QNetworkReply::NoError;
        if (ok) {
            QSaveFile out(file);
            ok = out.open(QIODevice::WriteOnly) && out.write(reply->readAll()) >= 0 && out.commit();
        }
        done(ok);
    });
}

void Api::retry(const QString &problem)
{
    const bool was = m_ready;
    m_ready = false;
    if (was || m_problem != problem) {
        m_problem = problem;
        emit readyChanged();
    }
    QTimer::singleShot(1000, this, &Api::connectToEngine);
}

void Api::startEngine()
{
    // Движку нужно время подняться и записать api.json - второй раз не раньше чем через 20 с.
    if (m_started.isValid() && m_started.elapsed() < 20000)
        return;
    QString exe = qEnvironmentVariable("SIMPLE_TALK_ENGINE");
    if (exe.isEmpty()) {
#ifdef Q_OS_WIN
        exe = QCoreApplication::applicationDirPath() + "/engine/SimpleTalkEngine.exe";
#else
        exe = QCoreApplication::applicationDirPath() + "/engine/simple-talk-engine";
#endif
    }
    if (!QFileInfo::exists(exe))
        return;
    m_started.start();
    qint64 pid = 0;
    const QStringList args{"serve", "--parent", QString::number(QCoreApplication::applicationPid())};
    if (!QProcess::startDetached(exe, args, QFileInfo(exe).absolutePath(), &pid))
        return;
    // Распознавание грузит все ядра: окно и остальная система не должны из-за него подвисать.
#ifdef Q_OS_WIN
    if (HANDLE h = OpenProcess(PROCESS_SET_INFORMATION, FALSE, DWORD(pid))) {
        SetPriorityClass(h, BELOW_NORMAL_PRIORITY_CLASS);
        CloseHandle(h);
    }
#else
    setpriority(PRIO_PROCESS, id_t(pid), 10);
#endif
}

void Api::connectToEngine()
{
    QFile f(dataDir() + "/api.json");
    if (!f.open(QIODevice::ReadOnly)) {
        startEngine();
        return retry(m_started.isValid() ? "Запускаю движок" : "Движок не найден");
    }
    const QJsonObject o = QJsonDocument::fromJson(f.readAll()).object();
    m_base = QUrl(QString("http://127.0.0.1:%1").arg(o.value("port").toInt()));
    m_token = o.value("token").toString().toUtf8();
    get("/status", this, [this](const QJsonDocument &status) {
        if (status.isNull()) {
            startEngine();
            return retry("Движок не отвечает");
        }
        m_ready = true;
        m_canRecord = status.object().value("recorder").toBool();
        m_detects = status.object().value("detects").toBool();
        m_version = status.object().value("version").toString();
        m_problem.clear();
        takeStatus(status.object());
        emit readyChanged();
        listen();
    });
}

void Api::refreshStatus()
{
    if (!m_ready)
        return;
    get("/status", this, [this](const QJsonDocument &status) {
        if (!status.isNull())
            takeStatus(status.object());
    });
}

void Api::takeStatus(const QJsonObject &status)
{
    m_installed = status.value("ready").toBool(true);
    m_helper = status.value("llm").toBool(false);
    m_helperState = status.value("helper").toString();
    emit statusChanged();
}

void Api::listen()
{
    QNetworkRequest req = request("/events");
    req.setRawHeader("Accept", "text/event-stream");
    req.setTransferTimeout(0);
    QNetworkReply *reply = m_net.get(req);
    connect(reply, &QNetworkReply::readyRead, this, [this, reply] {
        m_events += reply->readAll();
        for (qsizetype end; (end = m_events.indexOf("\n\n")) >= 0;) {
            const QByteArray block = m_events.left(end);
            m_events.remove(0, end + 2);
            for (const QByteArray &line : block.split('\n'))
                if (line.startsWith("data:"))
                    emit changed(QJsonDocument::fromJson(line.mid(5).trimmed()).object());
        }
    });
    // Поток оборвался - движок закрылся или перезапустился: заново через api.json, порт мог смениться.
    connect(reply, &QNetworkReply::finished, this, [this, reply] {
        reply->deleteLater();
        m_events.clear();
        retry("Движок не отвечает");
    });
}
