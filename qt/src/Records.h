#pragma once

#include <QAbstractListModel>
#include <QDateTime>
#include <QQmlEngine>
#include <QTimer>

// Список записей с поиском; обновляется по событиям движка.
class Records : public QAbstractListModel
{
    Q_OBJECT
    QML_ELEMENT
    Q_PROPERTY(int count READ count NOTIFY countChanged)
    // Все записи списком для обзора и тем: [{id, title, status, recorded, duration, words, topic}], recorded - мс от 1970.
    Q_PROPERTY(QVariantList rows READ all NOTIFY countChanged)

public:
    enum Role { IdRole = Qt::UserRole + 1, TitleRole, WhenRole, SpanRole, StatusRole, ProgressRole, ProblemRole, TopicRole };

    explicit Records(QObject *parent = nullptr);

    int rowCount(const QModelIndex &parent = {}) const override;
    QVariant data(const QModelIndex &index, int role) const override;
    QHash<int, QByteArray> roleNames() const override;

    int count() const { return rowCount(); }
    Q_INVOKABLE void search(const QString &text);
    // Самая длинная запись - для замера.
    Q_INVOKABLE QString longest() const;
    Q_INVOKABLE QString byTitle(const QString &title) const;
    Q_INVOKABLE QString titleOf(const QString &id) const;
    QVariantList all() const;
    Q_INVOKABLE void add(const QList<QUrl> &files);
    Q_INVOKABLE void remove(const QString &id);
    Q_INVOKABLE void restore(const QString &id);
    Q_INVOKABLE void retry(const QString &id);

signals:
    void countChanged();
    // Сообщение внизу окна; undo - запись, которую можно вернуть из корзины.
    void notice(const QString &text, const QString &undo = {});
    void restored(const QString &id);

private:
    struct Row {
        QString id, title, status, problem, topic;
        QDateTime recorded;
        double duration = 0;
        double progress = -1;
        int words = 0;
    };
    void reload();

    QList<Row> m_rows;
    QString m_search;
    QTimer m_later;
};
