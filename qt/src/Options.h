#pragma once

#include <QJsonObject>
#include <QObject>
#include <QQmlEngine>
#include <QStringList>

// Настройки движка: имя хозяина, деление по голосам, модели, запись созвона, выгрузка в Obsidian.
class Options : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    Q_PROPERTY(QString selfName READ selfName NOTIFY changed)
    Q_PROPERTY(bool diarize READ diarize NOTIFY changed)
    Q_PROPERTY(QStringList models READ models NOTIFY changed)
    Q_PROPERTY(bool transcribeNow READ transcribeNow NOTIFY changed)
    Q_PROPERTY(QString autoRecord READ autoRecord NOTIFY changed)
    Q_PROPERTY(QString vault READ vault NOTIFY changed)
    Q_PROPERTY(bool assistant READ assistant NOTIFY changed)
    Q_PROPERTY(QString llm READ llm NOTIFY changed)
    Q_PROPERTY(bool summaryNow READ summaryNow NOTIFY changed)

public:
    explicit Options(QObject *parent = nullptr) : QObject(parent) {}

    bool assistant() const { return m_value.value("assistant").toBool(false); }
    QString llm() const { return m_value.value("llm").toString(); }
    bool summaryNow() const { return m_value.value("summaryNow").toBool(false); }

    QString selfName() const { return m_value.value("selfName").toString(); }
    bool diarize() const { return m_value.value("diarize").toBool(true); }
    QStringList models() const { return m_value.value("models").toVariant().toStringList(); }
    bool transcribeNow() const { return m_value.value("transcribeNow").toBool(true); }
    QString autoRecord() const { return m_value.value("autoRecord").toString("ask"); }
    QString vault() const { return m_value.value("vault").toString(); }

    Q_INVOKABLE void load();
    // Меняет только переданные поля, например {"diarize": false}.
    Q_INVOKABLE void set(const QVariantMap &patch);

signals:
    void changed();
    void saved();
    void failed(const QString &text);

private:
    QJsonObject m_value;
};
