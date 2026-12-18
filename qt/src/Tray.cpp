#include "Tray.h"

#include <QIcon>

Tray *Tray::create(QQmlEngine *, QJSEngine *)
{
    static Tray *tray = new Tray;
    QJSEngine::setObjectOwnership(tray, QJSEngine::CppOwnership);
    return tray;
}

Tray::Tray(QObject *parent) : QObject(parent)
{
    m_available = QSystemTrayIcon::isSystemTrayAvailable();
    if (!m_available)
        return;
    QIcon icon;
    for (int size : {16, 24, 32, 48})
        icon.addFile(QString(":/res/tray-%1.png").arg(size), QSize(size, size));
    m_icon.setIcon(icon);
    connect(m_menu.addAction("Открыть Simple Talk"), &QAction::triggered, this, &Tray::openRequested);
    m_record = m_menu.addAction("Записать созвон");
    connect(m_record, &QAction::triggered, this, &Tray::recordRequested);
    m_menu.addSeparator();
    connect(m_menu.addAction("Выйти"), &QAction::triggered, this, &Tray::quitRequested);
    m_icon.setContextMenu(&m_menu);
    connect(&m_icon, &QSystemTrayIcon::activated, this, [this](QSystemTrayIcon::ActivationReason reason) {
        if (reason == QSystemTrayIcon::Trigger || reason == QSystemTrayIcon::DoubleClick)
            emit openRequested();
    });
    connect(&m_icon, &QSystemTrayIcon::messageClicked, this, &Tray::openRequested);
    update();
    m_icon.show();
}

void Tray::setCanRecord(bool on)
{
    if (m_canRecord == on)
        return;
    m_canRecord = on;
    update();
    emit changed();
}

void Tray::setRecording(bool on)
{
    if (m_recording == on)
        return;
    m_recording = on;
    update();
    emit changed();
}

void Tray::notify(const QString &title, const QString &text)
{
    if (m_available)
        m_icon.showMessage(title, text, m_icon.icon());
}

void Tray::update()
{
    if (!m_available)
        return;
    m_record->setVisible(m_canRecord);
    m_record->setText(m_recording ? "Остановить запись" : "Записать созвон");
    m_icon.setToolTip(m_recording ? "Simple Talk: идёт запись созвона" : "Simple Talk");
}
