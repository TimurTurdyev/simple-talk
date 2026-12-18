#include "Words.h"

#include <cmath>

namespace Words {

QDateTime date(const QString &iso)
{
    QDateTime d = QDateTime::fromString(iso, Qt::ISODateWithMs);
    if (!d.isValid())
        d = QDateTime::fromString(iso, Qt::ISODate);
    return d.toLocalTime();
}

QString day(const QDateTime &when)
{
    static const char *months[] = {"января", "февраля", "марта", "апреля", "мая", "июня", "июля",
                                   "августа", "сентября", "октября", "ноября", "декабря"};
    const QDate d = when.date();
    QString s = QString::number(d.day()) + " " + QString::fromUtf8(months[d.month() - 1]);
    if (d.year() != QDate::currentDate().year())
        s += " " + QString::number(d.year());
    return s;
}

QString when(const QDateTime &when)
{
    return day(when) + ", " + when.toString("HH:mm");
}

QString span(double seconds)
{
    const int s = int(std::lround(seconds));
    if (s < 60)
        return QString::number(s) + " с";
    const int m = (s + 30) / 60;
    if (m < 60)
        return QString::number(m) + " мин";
    return QString("%1 ч %2 мин").arg(m / 60).arg(m % 60, 2, 10, QChar('0'));
}

QString clock(double seconds)
{
    const int s = int(std::max(0.0, seconds));
    if (s >= 3600)
        return QString("%1:%2:%3").arg(s / 3600).arg(s / 60 % 60, 2, 10, QChar('0')).arg(s % 60, 2, 10, QChar('0'));
    return QString("%1:%2").arg(s / 60).arg(s % 60, 2, 10, QChar('0'));
}

QString ago(const QDateTime &when)
{
    const qint64 s = when.secsTo(QDateTime::currentDateTime());
    if (s < 60)
        return QStringLiteral("только что");
    if (s < 3600)
        return QString::number(s / 60) + " мин назад";
    if (s < 86400)
        return QString::number(s / 3600) + " ч назад";
    return day(when);
}

QString count(int n, const QString &one, const QString &few, const QString &many)
{
    const int tens = n % 100, ones = n % 10;
    const QString &word = (tens >= 11 && tens <= 14) ? many : ones == 1 ? one : (ones >= 2 && ones <= 4) ? few : many;
    return QString::number(n) + " " + word;
}

}
