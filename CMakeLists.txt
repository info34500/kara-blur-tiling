cmake_minimum_required(VERSION 3.16)
project(kara-blur-tiling VERSION 1.0.0)

set(QT_MIN_VERSION "6.6.0")
set(KF_MIN_VERSION "6.0.0")

find_package(ECM ${KF_MIN_VERSION} REQUIRED NO_MODULE)
set(CMAKE_MODULE_PATH ${ECM_MODULE_PATH})

include(KDEInstallDirs)
include(KDECMakeSettings)
include(KDECompilerSettings NO_POLICY_SCOPE)

find_package(Qt6 ${QT_MIN_VERSION} REQUIRED COMPONENTS Core Gui DBus Quick Widgets)
find_package(KF6 ${KF_MIN_VERSION} REQUIRED COMPONENTS CoreAddons Config WindowSystem)
find_package(KWin REQUIRED)

kcoreaddons_add_plugin(kwin_outlinebehind
    SOURCES src/outlinebehind.cpp
    INSTALL_NAMESPACE "kwin/effects/plugins"
)

target_link_libraries(kwin_outlinebehind PRIVATE KWin::kwin Qt6::Core Qt6::Gui KF6::CoreAddons)
