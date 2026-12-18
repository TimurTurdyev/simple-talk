set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# Модули только под LGPL: без Charts, Graphs, Quick 3D. Widgets - ради значка в трее (QSystemTrayIcon и его меню).
find_package(Qt6 6.8 REQUIRED COMPONENTS Core Gui Network Qml Quick QuickControls2 Multimedia Widgets)
qt_standard_project_setup(REQUIRES 6.8)

qt_add_executable(SimpleTalkWindow WIN32 MACOSX_BUNDLE
    src/main.cpp
    src/Api.cpp src/Api.h
    src/Records.cpp src/Records.h
    src/Replies.cpp src/Replies.h
    src/Probe.cpp src/Probe.h
    src/Words.cpp src/Words.h
    src/Platform.cpp src/Platform.h
    src/Setup.cpp src/Setup.h
    src/Options.cpp src/Options.h
    src/Feed.cpp src/Feed.h
    src/Tray.cpp src/Tray.h
)

target_include_directories(SimpleTalkWindow PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/src)

set_source_files_properties(qml/Theme.qml PROPERTIES QT_QML_SINGLETON_TYPE TRUE)

qt_add_qml_module(SimpleTalkWindow
    URI SimpleTalk
    VERSION 1.0
    QML_FILES
        qml/Main.qml
        qml/Theme.qml
        qml/RecordList.qml
        qml/RecordPage.qml
        qml/PlayerBar.qml
        qml/PlayIcon.qml
        qml/Toast.qml
        qml/SetupBanner.qml
        qml/SettingsPage.qml
        qml/CallPrompt.qml
        qml/ChatDialog.qml
        qml/VoiceDialog.qml
        qml/Icon.qml
        qml/PageHeader.qml
        qml/AskPage.qml
        qml/TasksPage.qml
        qml/PeoplePage.qml
        qml/TopicsPage.qml
        qml/TrashPage.qml
        qml/PhonePage.qml
        qml/TopicPicker.qml
        qml/RecorderBar.qml
        qml/OverviewPage.qml
)

set(fonts ${CMAKE_CURRENT_SOURCE_DIR}/../packaging/Fonts)
qt_add_resources(SimpleTalkWindow fonts
    PREFIX /fonts
    BASE ${fonts}
    FILES ${fonts}/PT_Serif-Web-Regular.ttf ${fonts}/PT_Serif-Web-Bold.ttf
)

target_link_libraries(SimpleTalkWindow PRIVATE
    Qt6::Core Qt6::Gui Qt6::Network Qt6::Qml Qt6::Quick Qt6::QuickControls2 Qt6::Multimedia Qt6::Widgets)

qt_add_resources(SimpleTalkWindow tray PREFIX / FILES res/tray-16.png res/tray-24.png res/tray-32.png res/tray-48.png)

if(MSVC)
    # Без /utf-8 MSVC читает исходники в cp1251.
    target_compile_options(SimpleTalkWindow PRIVATE /utf-8)
endif()
if(WIN32)
    target_link_libraries(SimpleTalkWindow PRIVATE psapi dwmapi)
    # Значок (IDI_ICON1 Qt ставит окнам сам) и название в диспетчере задач.
    set(SIMPLE_TALK_VERSION "0.0.0" CACHE STRING "версия программы")
    string(REPLACE "." "," SIMPLE_TALK_VERSION_COMMAS "${SIMPLE_TALK_VERSION}")
    configure_file(res/simple-talk.rc.in simple-talk.rc @ONLY)
    target_sources(SimpleTalkWindow PRIVATE ${CMAKE_CURRENT_BINARY_DIR}/simple-talk.rc)
else()
    # Значки панели: в Linux нет Segoe Fluent Icons, свой маленький шрифт с теми же кодами (scripts/icon-font.py).
    qt_add_resources(SimpleTalkWindow icon PREFIX / FILES res/simple-talk.png res/icons.ttf)
endif()

# Linux: окно и всё нужное из Qt рядом (cmake --install), библиотеки ищутся от самой программы.
if(UNIX AND NOT APPLE)
    set_target_properties(SimpleTalkWindow PROPERTIES INSTALL_RPATH "$ORIGIN/../lib")
    install(TARGETS SimpleTalkWindow RUNTIME DESTINATION bin)
    qt_generate_deploy_qml_app_script(TARGET SimpleTalkWindow OUTPUT_SCRIPT deploy NO_UNSUPPORTED_PLATFORM_ERROR)
    install(SCRIPT ${deploy})
endif()
