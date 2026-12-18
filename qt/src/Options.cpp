#include "Options.h"

#include "Api.h"

void Options::load()
{
    Api::instance()->get("/settings", this, [this](const QJsonDocument &doc) {
        if (doc.isNull())
            return;
        m_value = doc.object();
        emit changed();
    });
}

void Options::set(const QVariantMap &patch)
{
    Api::instance()->send("PATCH", "/settings", QJsonObject::fromVariantMap(patch), this, [this](bool ok, const QJsonDocument &reply) {
        if (!ok) {
            emit failed(Api::error(reply));
            // Поле в окне уже показывает новое значение: вернуть то, что на самом деле в движке.
            return emit changed();
        }
        m_value = reply.object();
        emit changed();
        emit saved();
    });
}
