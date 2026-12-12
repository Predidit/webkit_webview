cmake_minimum_required(VERSION 3.10)

set(PROJECT_NAME "webkit_webview")
project(${PROJECT_NAME} LANGUAGES CXX)

# Flutter's generated build refers to this target name.
set(PLUGIN_NAME "webkit_webview_plugin")
set(HOST_NAME "webkit_webview_host")

# WebKitGTK for GTK 3: the API with libsoup 3 (webkit2gtk-4.1),
# or with libsoup 2 (webkit2gtk-4.0) where 4.1 is missing.
find_package(PkgConfig REQUIRED)
pkg_check_modules(WebKit IMPORTED_TARGET webkit2gtk-4.1)
if(NOT WebKit_FOUND)
  pkg_check_modules(WebKit REQUIRED IMPORTED_TARGET webkit2gtk-4.0)
endif()
pkg_check_modules(GioUnix REQUIRED IMPORTED_TARGET gio-unix-2.0)

add_library(${PLUGIN_NAME} SHARED
  "webkit_webview_plugin.cc"
  "webview_core.cc"
  "host_process.cc"
  "value_conversion.cc"
)
apply_standard_settings(${PLUGIN_NAME})
target_compile_features(${PLUGIN_NAME} PRIVATE cxx_std_17)
set_target_properties(${PLUGIN_NAME} PROPERTIES CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)
target_include_directories(${PLUGIN_NAME} INTERFACE "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_link_libraries(${PLUGIN_NAME} PRIVATE
  flutter PkgConfig::GTK PkgConfig::WebKit PkgConfig::GioUnix ${CMAKE_DL_LIBS})

# Runs embedded web views in a process of their own, on the nested display it is given.
add_executable(${HOST_NAME} "host_main.cc" "webview_core.cc")
apply_standard_settings(${HOST_NAME})
target_compile_features(${HOST_NAME} PRIVATE cxx_std_17)
target_link_libraries(${HOST_NAME} PRIVATE PkgConfig::GTK PkgConfig::WebKit PkgConfig::GioUnix)
add_dependencies(${PLUGIN_NAME} ${HOST_NAME})

# Installed next to the plugin library in the bundle's lib directory, where the plugin looks for
# it. Not one of the bundled libraries: those are installed without the executable bit. A relative
# destination is resolved against the bundle when the application is installed.
install(PROGRAMS "$<TARGET_FILE:${HOST_NAME}>" DESTINATION lib COMPONENT Runtime)

# List of absolute paths to libraries that should be bundled with the plugin.
set(webkit_webview_bundled_libraries
  ""
  PARENT_SCOPE
)
