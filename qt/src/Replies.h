#pragma once

#include <QAbstractListModel>
#include <QQmlEngine>
#include <QUrl>

// Реплики открытой записи и звук к ней.
class Replies : public QAbstractListModel
{
    Q_OBJECT
    QML_ELEMENT
    Q_PROPERTY(QString recordId READ recordId NOTIFY loaded)
    Q_PROPERTY(QString title READ title NOTIFY loaded)
    Q_PROPERTY(QString subtitle READ subtitle NOTIFY loaded)
    Q_PROPERTY(QUrl audio READ audio NOTIFY loaded)
    Q_PROPERTY(int count READ count NOTIFY loaded)
    Q_PROPERTY(bool loading READ loading NOTIFY loadingChanged)
    Q_PROPERTY(QString selected READ selected NOTIFY loadingChanged)
    Q_PROPERTY(QString status READ status NOTIFY loaded)
    Q_PROPERTY(QString problem READ problem NOTIFY loaded)
    Q_PROPERTY(QString topic READ topic NOTIFY loaded)
    Q_PROPERTY(QString summary READ summary NOTIFY loaded)
    // Где прозвучали пункты выжимки: текст пункта - секунда.
    Q_PROPERTY(QVariantMap summaryAt READ summaryAt NOTIFY loaded)
    Q_PROPERTY(bool summarizing READ summarizing NOTIFY summarizingChanged)

public:
    QString summary() const { return m_summary; }
    QVariantMap summaryAt() const { return m_summaryAt; }
    bool summarizing() const { return m_summarizing; }
    // Написать выжимку помощником (заново, если уже есть); готовая приходит в loaded.
    Q_INVOKABLE void summarize();
    enum Role { StartRole = Qt::UserRole + 1, SpeakerRole, LabelRole, TextRole, VoiceRole, TimeRole, ContinuesRole };

    explicit Replies(QObject *parent = nullptr);

    int rowCount(const QModelIndex &parent = {}) const override;
    QVariant data(const QModelIndex &index, int role) const override;
    QHash<int, QByteArray> roleNames() const override;

    QString recordId() const { return m_id; }
    QString title() const { return m_title; }
    QString subtitle() const { return m_subtitle; }
    QUrl audio() const { return m_audio; }
    int count() const { return rowCount(); }
    bool loading() const { return m_loading; }
    QString selected() const { return m_pending; }
    QString status() const { return m_status; }
    QString problem() const { return m_problem; }
    QString topic() const { return m_topic; }

    Q_INVOKABLE void load(const QString &id);
    // Реплика, которая звучит на этой секунде: последняя начавшаяся.
    Q_INVOKABLE int indexAt(double seconds) const;
    // label - метка голоса из распознавания ("голос 2"), name - как его назвать; пустое имя убирает.
    Q_INVOKABLE void rename(const QString &label, const QString &name);
    Q_INVOKABLE void edit(int row, const QString &text);
    Q_INVOKABLE void retitle(const QString &title);
    Q_INVOKABLE void save(const QString &format, const QUrl &file);
    Q_INVOKABLE void clear();
    // Пустой id - убрать тему; name - создать новую тему и отнести запись к ней.
    Q_INVOKABLE void setTopic(const QString &topic);
    Q_INVOKABLE void newTopic(const QString &name);

signals:
    void loaded();
    void loadingChanged();
    void summarizingChanged();
    void notice(const QString &text);

private:
    struct Row {
        double start = 0;
        QString speaker, label, text;
        int voice = 0;
        int first = 0, last = 0;
        bool continues = false;
    };
    void apply(const QJsonDocument &doc);
    void patch(const QJsonObject &body);

    QList<Row> m_rows;
    QString m_id, m_pending, m_title, m_subtitle, m_status, m_problem, m_topic, m_summary;
    QVariantMap m_summaryAt;
    QUrl m_audio;
    bool m_loading = false;
    bool m_summarizing = false;
};
