#include "Records.h"

#include "Api.h"
#include "Words.h"

#include <QDir>
#include <QJsonArray>
#include <QUrlQuery>

Records::Records(QObject *parent) : QAbstractListModel(parent)
{
    // Пачка событий во время обработки - одна перезагрузка.
    m_later.setSingleShot(true);
    m_later.setInterval(300);
    connect(&m_later, &QTimer::timeout, this, &Records::reload);
    Api *api = Api::instance();
    connect(api, &Api::readyChanged, this, [this, api] { if (api->ready()) reload(); });
    connect(api, &Api::changed, this, [this](const QJsonObject &e) {
        if (e.value("kind").toString() != "recorder" && !m_later.isActive())
            m_later.start();
    });
    if (api->ready())
        reload();
}

int Records::rowCount(const QModelIndex &parent) const
{
    return parent.isValid() ? 0 : int(m_rows.size());
}

QHash<int, QByteArray> Records::roleNames() const
{
    return {{IdRole, "recordId"}, {TitleRole, "title"}, {WhenRole, "when"}, {SpanRole, "span"},
            {StatusRole, "status"}, {ProgressRole, "progress"}, {ProblemRole, "problem"}, {TopicRole, "topic"}};
}

QVariant Records::data(const QModelIndex &index, int role) const
{
    if (!index.isValid() || index.row() >= m_rows.size())
        return {};
    const Row &r = m_rows[index.row()];
    switch (role) {
    case IdRole: return r.id;
    case TitleRole: return r.title;
    case WhenRole: return Words::when(r.recorded);
    case SpanRole: return r.duration > 0 ? Words::span(r.duration) : QString();
    case StatusRole: return r.status;
    case ProgressRole: return r.progress;
    case ProblemRole: return r.problem;
    case TopicRole: return r.topic;
    }
    return {};
}

void Records::search(const QString &text)
{
    m_search = text.trimmed();
    reload();
}

QString Records::longest() const
{
    const Row *best = nullptr;
    for (const Row &r : m_rows)
        if (r.status == "done" && (!best || r.duration > best->duration))
            best = &r;
    return best ? best->id : QString();
}

QString Records::byTitle(const QString &title) const
{
    for (const Row &r : m_rows)
        if (r.title == title)
            return r.id;
    return {};
}

QString Records::titleOf(const QString &id) const
{
    for (const Row &r : m_rows)
        if (r.id == id)
            return r.title;
    return {};
}

QVariantList Records::all() const
{
    QVariantList out;
    for (const Row &r : m_rows)
        out.append(QVariantMap{{"id", r.id}, {"title", r.title}, {"status", r.status}, {"recorded", r.recorded.toMSecsSinceEpoch()},
                               {"duration", r.duration}, {"words", r.words}, {"topic", r.topic}});
    return out;
}

void Records::add(const QList<QUrl> &files)
{
    QJsonArray paths;
    for (const QUrl &url : files)
        if (url.isLocalFile())
            paths.append(QDir::toNativeSeparators(url.toLocalFile()));
    if (paths.isEmpty())
        return;
    Api::instance()->send("POST", "/records", {{"paths", paths}}, this, [this, n = int(paths.size())](bool ok, const QJsonDocument &body) {
        if (!ok)
            return emit notice("Не добавилось: " + Api::error(body));
        emit notice(n == 1 ? QStringLiteral("Запись добавлена, расшифровываю")
                           : "Добавлено " + Words::count(n, "запись", "записи", "записей") + ", расшифровываю");
        reload();
    });
}

void Records::remove(const QString &id)
{
    Api::instance()->send("DELETE", "/records/" + id, {}, this, [this, id](bool ok, const QJsonDocument &body) {
        if (!ok)
            return emit notice("Не удалилось: " + Api::error(body));
        emit notice("Запись в корзине", id);
        reload();
    });
}

void Records::restore(const QString &id)
{
    Api::instance()->send("POST", "/records/" + id + "/restore", {}, this, [this, id](bool ok, const QJsonDocument &body) {
        emit notice(ok ? QStringLiteral("Запись вернулась") : "Не вернулась: " + Api::error(body));
        if (ok)
            emit restored(id);
        reload();
    });
}

void Records::retry(const QString &id)
{
    Api::instance()->send("POST", "/records/" + id + "/retry", {}, this, [this](bool ok, const QJsonDocument &body) {
        if (!ok)
            emit notice("Не запустилось: " + Api::error(body));
        reload();
    });
}

void Records::reload()
{
    QString path = "/records";
    if (!m_search.isEmpty()) {
        QUrlQuery q;
        q.addQueryItem("search", m_search);
        path += "?" + q.toString(QUrl::FullyEncoded);
    }
    const QString asked = m_search;
    Api::instance()->get(path, this, [this, asked](const QJsonDocument &doc) {
        if (doc.isNull() || asked != m_search)
            return;
        QList<Row> rows;
        for (const QJsonValue &v : doc.array()) {
            const QJsonObject o = v.toObject();
            Row r;
            r.id = o.value("id").toString();
            r.title = o.value("title").toString();
            r.status = o.value("status").toString();
            r.problem = o.value("error").toString();
            r.topic = o.value("topic").toString();
            r.recorded = Words::date(o.value("recorded").toString());
            r.duration = o.value("duration").toDouble();
            r.words = o.value("words").toInt();
            const QJsonObject p = o.value("progress").toObject();
            if (p.value("total").toInt() > 0)
                r.progress = p.value("done").toDouble() / p.value("total").toDouble();
            rows.append(r);
        }
        beginResetModel();
        m_rows = rows;
        endResetModel();
        emit countChanged();
    });
}
