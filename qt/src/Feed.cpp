#include "Feed.h"

#include "Api.h"

#include <QJsonObject>

Feed::Feed(QObject *parent) : QObject(parent)
{
    m_later.setSingleShot(true);
    m_later.setInterval(400);
    connect(&m_later, &QTimer::timeout, this, &Feed::reload);
    Api *api = Api::instance();
    connect(api, &Api::readyChanged, this, [this, api] { if (api->ready()) reload(); });
    connect(api, &Api::changed, this, [this](const QJsonObject &e) {
        if (e.value("kind").toString() != "recorder" && !m_later.isActive())
            m_later.start();
    });
}

void Feed::setPath(const QString &path)
{
    if (path == m_path)
        return;
    m_path = path;
    emit pathChanged();
    reload();
}

void Feed::reload()
{
    if (m_path.isEmpty() || !Api::instance()->ready())
        return;
    const QString asked = m_path;
    Api::instance()->get(m_path, this, [this, asked](const QJsonDocument &doc) {
        if (doc.isNull() || asked != m_path)
            return;
        m_items = doc.toVariant().toList();
        m_loaded = true;
        emit itemsChanged();
    });
}
