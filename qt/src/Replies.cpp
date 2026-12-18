#include "Replies.h"

#include "Api.h"
#include "Words.h"

#include <QDir>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonObject>
#include <QTimer>
#include <algorithm>

Replies::Replies(QObject *parent) : QAbstractListModel(parent)
{
    // Открытую запись дообработали или поправили в другом окне - показать свежую.
    connect(Api::instance(), &Api::changed, this, [this](const QJsonObject &e) {
        if (!m_id.isEmpty() && e.value("id").toString() == m_id && !m_loading)
            load(m_id);
    });
}

int Replies::rowCount(const QModelIndex &parent) const
{
    return parent.isValid() ? 0 : int(m_rows.size());
}

QHash<int, QByteArray> Replies::roleNames() const
{
    return {{StartRole, "start"}, {SpeakerRole, "speaker"}, {LabelRole, "label"}, {TextRole, "text"},
            {VoiceRole, "voice"}, {TimeRole, "time"}, {ContinuesRole, "continues"}};
}

QVariant Replies::data(const QModelIndex &index, int role) const
{
    if (!index.isValid() || index.row() >= m_rows.size())
        return {};
    const Row &r = m_rows[index.row()];
    switch (role) {
    case StartRole: return r.start;
    case SpeakerRole: return r.speaker;
    case LabelRole: return r.label;
    case TextRole: return r.text;
    case VoiceRole: return r.voice;
    case TimeRole: return Words::clock(r.start);
    case ContinuesRole: return r.continues;
    }
    return {};
}

int Replies::indexAt(double seconds) const
{
    const auto it = std::upper_bound(m_rows.cbegin(), m_rows.cend(), seconds,
                                     [](double s, const Row &r) { return s < r.start; });
    return int(it - m_rows.cbegin()) - 1;
}

void Replies::clear()
{
    m_pending.clear();
    m_id.clear();
    beginResetModel();
    m_rows.clear();
    endResetModel();
    emit loadingChanged();
    emit loaded();
}

void Replies::load(const QString &id)
{
    m_pending = id;
    m_loading = true;
    emit loadingChanged();
    Api::instance()->get("/records/" + id, this, [this, id](const QJsonDocument &doc) {
        if (id != m_pending)
            return;
        m_loading = false;
        emit loadingChanged();
        if (doc.isNull())
            return;
        apply(doc);
    });
}

void Replies::apply(const QJsonDocument &doc)
{
    const QJsonObject record = doc.object().value("record").toObject();
    const QJsonObject view = doc.object().value("view").toObject();
    const QJsonArray replies = doc.object().value("replies").toArray();

    // Имя на экране -> метка голоса: переименовать можно и уже названный голос.
    QHash<QString, QString> labels;
    const QJsonObject names = record.value("names").toObject();
    for (auto it = names.begin(); it != names.end(); ++it)
        if (!it.value().toString().isEmpty())
            labels.insert(it.value().toString(), it.key());

    // Цвет голоса по месту в записи, как на Маке: "я" - всегда чернила, остальные по очереди появления.
    QHash<QString, int> voices;
    for (const QJsonValue &v : replies)
        if (v.toObject().value("speaker").toString() == "я")
            voices.insert("я", 0);
    QList<Row> rows;
    rows.reserve(replies.size());
    for (const QJsonValue &v : replies) {
        const QJsonObject o = v.toObject();
        Row r;
        r.start = o.value("start").toDouble();
        r.speaker = o.value("speaker").toString();
        r.label = labels.value(r.speaker, r.speaker);
        r.text = o.value("text").toString();
        r.first = o.value("first").toInt();
        r.last = o.value("last").toInt();
        if (!voices.contains(r.speaker))
            voices.insert(r.speaker, int(voices.size()));
        r.voice = voices.value(r.speaker) % 6;
        r.continues = !rows.isEmpty() && rows.last().speaker == r.speaker;
        rows.append(r);
    }

    // Для замера на длинной записи: SIMPLE_TALK_REPEAT=8 повторяет реплики подряд.
    const int repeat = std::max(1, qEnvironmentVariableIntValue("SIMPLE_TALK_REPEAT"));
    const double length = rows.isEmpty() ? 0 : rows.last().start + 5;
    const QList<Row> once = rows;
    for (int k = 1; k < repeat; ++k)
        for (Row r : once) {
            r.start += k * length;
            rows.append(r);
        }

    const QString id = record.value("id").toString();
    // Та же запись после правки: строки на месте, прокрутка не прыгает.
    if (id == m_id && rows.size() == m_rows.size()) {
        m_rows = rows;
        if (!m_rows.isEmpty())
            emit dataChanged(index(0), index(int(m_rows.size()) - 1));
    } else {
        beginResetModel();
        m_rows = rows;
        endResetModel();
    }
    m_id = id;
    m_title = record.value("title").toString();
    m_status = record.value("status").toString();
    m_problem = record.value("error").toString();
    m_topic = record.value("topic").toString();
    const double duration = view.value("duration").toDouble();
    QStringList parts{Words::when(Words::date(record.value("recorded").toString()))};
    if (duration > 0)
        parts << Words::span(duration);
    if (!m_rows.isEmpty())
        parts << Words::count(int(m_rows.size()), "реплика", "реплики", "реплик");
    m_subtitle = parts.join(", ");
    m_summary = view.value("summary").toString();
    m_summaryAt = doc.object().value("summaryAt").toObject().toVariantMap();
    const QJsonArray files = record.value("files").toArray();
    m_audio = files.isEmpty() ? QUrl() : QUrl::fromLocalFile(QDir::fromNativeSeparators(files.first().toString()));
    emit loaded();
}

void Replies::summarize()
{
    if (m_summarizing || m_id.isEmpty())
        return;
    const QString id = m_id;
    m_summarizing = true;
    emit summarizingChanged();
    Api::instance()->send("POST", "/records/" + id + "/summary", {}, this, [this, id](bool ok, const QJsonDocument &reply) {
        m_summarizing = false;
        emit summarizingChanged();
        if (!ok)
            emit notice("Выжимка не написалась: " + Api::error(reply));
        else if (id == m_id)
            apply(reply);
    });
}

void Replies::patch(const QJsonObject &body)
{
    const QString id = m_id;
    Api::instance()->send("PATCH", "/records/" + id, body, this, [this, id](bool ok, const QJsonDocument &reply) {
        if (!ok)
            emit notice("Не сохранилось: " + Api::error(reply));
        if (id == m_id)
            load(id);
    });
}

void Replies::rename(const QString &label, const QString &name)
{
    patch({{"names", QJsonObject{{label, name.trimmed()}}}});
}

void Replies::retitle(const QString &title)
{
    if (!title.trimmed().isEmpty())
        patch({{"title", title.trimmed()}});
}

void Replies::edit(int row, const QString &text)
{
    if (row < 0 || row >= m_rows.size() || text.trimmed() == m_rows[row].text)
        return;
    const QString id = m_id;
    const QJsonObject body{{"from", m_rows[row].first}, {"to", m_rows[row].last}, {"text", text.trimmed()}};
    Api::instance()->send("POST", "/records/" + id + "/edit", body, this, [this, id](bool ok, const QJsonDocument &reply) {
        if (!ok)
            emit notice("Правка не сохранилась: " + Api::error(reply));
        if (id == m_id)
            load(id);
    });
}

void Replies::save(const QString &format, const QUrl &file)
{
    const QString path = file.toLocalFile();
    Api::instance()->download("/records/" + m_id + "/export?format=" + format, path, this, [this, path](bool ok) {
        emit notice(ok ? "Сохранено: " + QFileInfo(path).fileName() : QStringLiteral("Не сохранилось"));
    });
}

void Replies::setTopic(const QString &topic)
{
    const QString id = m_id;
    const QJsonObject body = topic.isEmpty() ? QJsonObject{} : QJsonObject{{"topic", topic}};
    Api::instance()->send("PUT", "/records/" + id + "/topic", body, this, [this, id](bool ok, const QJsonDocument &reply) {
        if (!ok)
            emit notice("Тема не сохранилась: " + Api::error(reply));
        if (id == m_id)
            load(id);
    });
}

void Replies::newTopic(const QString &name)
{
    if (name.trimmed().isEmpty())
        return;
    const QString id = m_id;
    Api::instance()->send("PUT", "/records/" + id + "/topic", {{"name", name.trimmed()}}, this, [this, id](bool ok, const QJsonDocument &reply) {
        if (!ok)
            emit notice("Тема не создалась: " + Api::error(reply));
        if (id == m_id)
            load(id);
    });
}
