#pragma once

#include <QDateTime>
#include <QString>

// Подписи по-русски: даты, длительность, число с существительным.
namespace Words {

QDateTime date(const QString &iso);
// "17 октября", для прошлых лет - "17 октября 2025".
QString day(const QDateTime &when);
// "17 октября, 14:30".
QString when(const QDateTime &when);
// "45 с", "12 мин", "1 ч 05 мин".
QString span(double seconds);
// "4:05", "1:02:03".
QString clock(double seconds);
// "только что", "5 мин назад", "3 ч назад", дальше - день.
QString ago(const QDateTime &when);
// count(3, "реплика", "реплики", "реплик") -> "3 реплики".
QString count(int n, const QString &one, const QString &few, const QString &many);

}
