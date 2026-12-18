#include "Probe.h"

#include <QCoreApplication>
#include <QDateTime>
#include <QFile>
#include <QSGRendererInterface>
#include <algorithm>
#include <cstdio>

#if defined(Q_OS_WIN)
#define NOMINMAX
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <psapi.h>
#elif defined(Q_OS_MACOS)
#include <mach/mach.h>
#endif

static QElapsedTimer &startClock()
{
    static QElapsedTimer t;
    return t;
}

void Probe::markStart()
{
    startClock().start();
}

Probe *Probe::create(QQmlEngine *, QJSEngine *)
{
    static Probe *probe = new Probe;
    QJSEngine::setObjectOwnership(probe, QJSEngine::CppOwnership);
    return probe;
}

Probe::Probe(QObject *parent) : QObject(parent) {}

bool Probe::enabled() const
{
    return qEnvironmentVariableIsSet("SIMPLE_TALK_PROBE");
}

QString Probe::memory()
{
#if defined(Q_OS_WIN)
    PROCESS_MEMORY_COUNTERS_EX m{};
    GetProcessMemoryInfo(GetCurrentProcess(), reinterpret_cast<PROCESS_MEMORY_COUNTERS *>(&m), sizeof(m));
    return QString("private_mb=%1 working_mb=%2").arg(m.PrivateUsage >> 20).arg(m.WorkingSetSize >> 20);
#elif defined(Q_OS_MACOS)
    task_vm_info_data_t info{};
    mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
    task_info(mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&info), &n);
    return QString("footprint_mb=%1").arg(info.phys_footprint >> 20);
#else
    QFile f("/proc/self/status");
    if (f.open(QIODevice::ReadOnly))
        for (const QByteArray &l : f.readAll().split('\n'))
            if (l.startsWith("VmRSS:"))
                return QString("rss_mb=%1").arg(l.mid(6).trimmed().split(' ').first().toLongLong() >> 10);
    return {};
#endif
}

void Probe::line(const QString &text)
{
    m_lines << text;
    std::fprintf(stderr, "%s\n", text.toUtf8().constData());
}

void Probe::watch(QQuickWindow *window)
{
    if (!enabled() || !window)
        return;
    // Кадры отдаёт поток отрисовки, поэтому без очереди и под замком.
    connect(window, &QQuickWindow::frameSwapped, this, [this, window] {
        const qint64 now = startClock().nsecsElapsed();
        QMutexLocker lock(&m_lock);
        if (!m_first) {
            m_first = true;
            const qint64 epoch = QDateTime::currentMSecsSinceEpoch();
            QMetaObject::invokeMethod(this, [this, now, epoch, window] {
                static const char *apis[] = {"unknown", "software", "openvg", "opengl", "direct3d11", "vulkan", "metal", "null", "direct3d12"};
                const int api = int(window->rendererInterface()->graphicsApi());
                line(QString("graphics=%1 dpr=%2 size=%3x%4").arg(apis[api < 9 ? api : 0]).arg(window->devicePixelRatio())
                         .arg(window->width()).arg(window->height()));
                line(QString("first_frame_ms=%1 first_frame_epoch_ms=%2 %3").arg(now / 1000000).arg(epoch).arg(memory()));
            });
        }
        if (m_recording)
            m_frames.append(now);
    }, Qt::DirectConnection);
}

void Probe::mark(const QString &name)
{
    line(QString("%1_ms=%2 %3").arg(name).arg(startClock().elapsed()).arg(memory()));
}

void Probe::framesStart()
{
    QMutexLocker lock(&m_lock);
    m_frames.clear();
    m_recording = true;
}

void Probe::framesStop(const QString &name)
{
    QList<double> gaps;
    {
        QMutexLocker lock(&m_lock);
        m_recording = false;
        for (qsizetype i = 1; i < m_frames.size(); ++i)
            gaps.append((m_frames[i] - m_frames[i - 1]) / 1e6);
    }
    if (gaps.isEmpty())
        return line(name + "_frames=0");
    std::sort(gaps.begin(), gaps.end());
    double sum = 0;
    for (double g : gaps)
        sum += g;
    const auto over = [&](double ms) { return int(gaps.end() - std::upper_bound(gaps.begin(), gaps.end(), ms)); };
    line(QString("%1_frames=%2 avg_ms=%3 p95_ms=%4 max_ms=%5 over25=%6 over50=%7")
             .arg(name).arg(gaps.size() + 1)
             .arg(sum / gaps.size(), 0, 'f', 1)
             .arg(gaps[qsizetype(gaps.size() * 0.95)], 0, 'f', 1)
             .arg(gaps.last(), 0, 'f', 1)
             .arg(over(25)).arg(over(50)));
}

void Probe::finish()
{
    mark("finish");
    QFile f(qEnvironmentVariable("SIMPLE_TALK_PROBE"));
    if (f.open(QIODevice::WriteOnly | QIODevice::Truncate))
        f.write(m_lines.join('\n').toUtf8() + '\n');
    QCoreApplication::quit();
}
