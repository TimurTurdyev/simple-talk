#include "Setup.h"

#include "Api.h"

#include <QJsonArray>

Setup::Setup(QObject *parent) : QObject(parent)
{
    m_poll.setSingleShot(true);
    m_poll.setInterval(1500);
    connect(&m_poll, &QTimer::timeout, this, &Setup::refresh);
    Api *api = Api::instance();
    connect(api, &Api::readyChanged, this, [this, api] { if (api->ready()) refresh(); });
    if (api->ready())
        refresh();
}

void Setup::refresh()
{
    Api::instance()->get("/setup", this, [this](const QJsonDocument &doc) {
        if (doc.isNull())
            return;
        const QJsonObject o = doc.object();
        m_known = true;
        m_ready = o.value("ready").toBool();
        m_running = o.value("running").toBool();
        const QJsonArray lines = o.value("lines").toArray();
        m_line = lines.isEmpty() ? QString() : lines.last().toString();
        m_problem = o.value("error").toString();
        emit changed();
        if (m_running)
            m_poll.start();
    });
}

void Setup::start()
{
    m_problem.clear();
    m_running = true;
    emit changed();
    Api::instance()->send("POST", "/setup", {}, this, [this](bool ok, const QJsonDocument &body) {
        if (!ok) {
            m_running = false;
            m_problem = Api::error(body);
            emit changed();
            return;
        }
        refresh();
    });
}
