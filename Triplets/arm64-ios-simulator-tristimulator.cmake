set(VCPKG_TARGET_ARCHITECTURE arm64)
set(VCPKG_CRT_LINKAGE dynamic)
set(VCPKG_LIBRARY_LINKAGE static)

set(VCPKG_CMAKE_SYSTEM_NAME iOS)
set(VCPKG_OSX_ARCHITECTURES arm64)
set(VCPKG_OSX_SYSROOT iphonesimulator)
set(VCPKG_OSX_DEPLOYMENT_TARGET 18.0)

set(VCPKG_BUILD_TYPE release)

# OpenColorIO's SystemMonitor.cpp includes SystemMonitor_macos.cpp under
# `#elif __APPLE__`, which pulls in macOS-only <IOKit/graphics/IOGraphicsLib.h>.
# Defining OCIO_HEADLESS_ENABLED selects the no-op SystemMonitorsImpl stub on iOS.
if(PORT STREQUAL "opencolorio")
    set(VCPKG_C_FLAGS "${VCPKG_C_FLAGS} -DOCIO_HEADLESS_ENABLED")
    set(VCPKG_CXX_FLAGS "${VCPKG_CXX_FLAGS} -DOCIO_HEADLESS_ENABLED")
endif()
