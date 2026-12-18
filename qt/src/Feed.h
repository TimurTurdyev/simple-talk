#pragma once

#include <QObject>
#include <QQmlEngine>
#include <QTimer>
#include <QVariantList>

// Список из движка по адресу (люди, темы, задачи, корзина); перечитывается по событиям движка.
class Feed : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    Q_PROPERTY(QString path READ path WRITE setPath NOTIFY pathChanged)
    Q_PROPERTY(QVariantList items READ items NOTIFY itemsChanged)
    Q_PROPERTY(bool loaded READ loaded NOTIFY itemsChanged)

public:
    explicit Feed(QObject *parent = nullptr);

    QString path() const { return m_path; }
    void setPath(const QString &path);
    QVariantList items() const { return m_items; }
    bool loaded() const { return m_loaded; }

    Q_INVOKABLE void reload();

signals:
    void pathChanged();
    void itemsChanged();

private:
    QString m_path;
    QVariantList m_items;
    bool m_loaded = false;
    QTimer m_later;
};
