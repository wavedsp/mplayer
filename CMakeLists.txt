cmake_minimum_required(VERSION 3.20)

project(mplayer VERSION 1.0.0 LANGUAGES CXX OBJCXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_OBJCXX_STANDARD 17)
set(CMAKE_OBJCXX_STANDARD_REQUIRED ON)

set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(BUILD_BINDINGS OFF CACHE BOOL "" FORCE)
set(BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(BUILD_TESTING OFF CACHE BOOL "" FORCE)
set(WITH_ZLIB OFF CACHE BOOL "" FORCE)
set(WITH_APE ON CACHE BOOL "" FORCE)
set(WITH_DSF OFF CACHE BOOL "" FORCE)
set(WITH_MATROSKA OFF CACHE BOOL "" FORCE)
set(WITH_MOD OFF CACHE BOOL "" FORCE)
set(WITH_SHORTEN OFF CACHE BOOL "" FORCE)
set(WITH_TRUEAUDIO OFF CACHE BOOL "" FORCE)
set(WITH_VORBIS ON CACHE BOOL "" FORCE)
add_subdirectory(third_party/taglib EXCLUDE_FROM_ALL)

if(NOT CMAKE_OSX_ARCHITECTURES)
    set(CMAKE_OSX_ARCHITECTURES "${CMAKE_HOST_SYSTEM_PROCESSOR}")
endif()
if(NOT CMAKE_OSX_DEPLOYMENT_TARGET)
    set(CMAKE_OSX_DEPLOYMENT_TARGET "12.0")
endif()

set(MPLAYER_ICON_SOURCE "${CMAKE_SOURCE_DIR}/assets/mplayer.svg")
set(MPLAYER_ICON_PNG "${CMAKE_CURRENT_BINARY_DIR}/MPlayer-1024.png")
set(MPLAYER_ICONSET "${CMAKE_CURRENT_BINARY_DIR}/MPlayer.iconset")
set(MPLAYER_ICON "${CMAKE_CURRENT_BINARY_DIR}/MPlayer.icns")

find_program(MPLAYER_SWIFT_EXECUTABLE swift REQUIRED)
find_program(MPLAYER_SIPS_EXECUTABLE sips REQUIRED)
find_program(MPLAYER_ICONUTIL_EXECUTABLE iconutil REQUIRED)

add_custom_command(
    OUTPUT "${MPLAYER_ICON}"
    COMMAND "${CMAKE_COMMAND}" -E rm -rf "${MPLAYER_ICONSET}" "${MPLAYER_ICON_PNG}"
    COMMAND "${CMAKE_COMMAND}" -E make_directory "${MPLAYER_ICONSET}"
    COMMAND "${MPLAYER_SWIFT_EXECUTABLE}" "${CMAKE_SOURCE_DIR}/tools/render-icon.swift" "${MPLAYER_ICON_SOURCE}" "${MPLAYER_ICON_PNG}"
    COMMAND "${MPLAYER_SIPS_EXECUTABLE}" -z 16 16 "${MPLAYER_ICON_PNG}" --out "${MPLAYER_ICONSET}/icon_16x16.png"
    COMMAND "${MPLAYER_SIPS_EXECUTABLE}" -z 32 32 "${MPLAYER_ICON_PNG}" --out "${MPLAYER_ICONSET}/icon_16x16@2x.png"
    COMMAND "${MPLAYER_SIPS_EXECUTABLE}" -z 32 32 "${MPLAYER_ICON_PNG}" --out "${MPLAYER_ICONSET}/icon_32x32.png"
    COMMAND "${MPLAYER_SIPS_EXECUTABLE}" -z 64 64 "${MPLAYER_ICON_PNG}" --out "${MPLAYER_ICONSET}/icon_32x32@2x.png"
    COMMAND "${MPLAYER_SIPS_EXECUTABLE}" -z 128 128 "${MPLAYER_ICON_PNG}" --out "${MPLAYER_ICONSET}/icon_128x128.png"
    COMMAND "${MPLAYER_SIPS_EXECUTABLE}" -z 256 256 "${MPLAYER_ICON_PNG}" --out "${MPLAYER_ICONSET}/icon_128x128@2x.png"
    COMMAND "${MPLAYER_SIPS_EXECUTABLE}" -z 256 256 "${MPLAYER_ICON_PNG}" --out "${MPLAYER_ICONSET}/icon_256x256.png"
    COMMAND "${MPLAYER_SIPS_EXECUTABLE}" -z 512 512 "${MPLAYER_ICON_PNG}" --out "${MPLAYER_ICONSET}/icon_256x256@2x.png"
    COMMAND "${MPLAYER_SIPS_EXECUTABLE}" -z 512 512 "${MPLAYER_ICON_PNG}" --out "${MPLAYER_ICONSET}/icon_512x512.png"
    COMMAND "${MPLAYER_SIPS_EXECUTABLE}" -z 1024 1024 "${MPLAYER_ICON_PNG}" --out "${MPLAYER_ICONSET}/icon_512x512@2x.png"
    COMMAND "${MPLAYER_ICONUTIL_EXECUTABLE}" -c icns "${MPLAYER_ICONSET}" -o "${MPLAYER_ICON}"
    DEPENDS "${MPLAYER_ICON_SOURCE}" "${CMAKE_SOURCE_DIR}/tools/render-icon.swift"
    COMMENT "Generating MPlayer application icon"
    VERBATIM
)

# FFmpeg (LGPL, shared) plays what AVFoundation cannot; build it once with tools/build-ffmpeg.sh.
set(MPLAYER_FFMPEG "${CMAKE_SOURCE_DIR}/third_party/ffmpeg/install")
# The versioned libraries (libavcodec.63.dylib) are linked directly: copying the tree without preserving symlinks
# leaves the unversioned libavcodec.dylib names as empty files.
file(GLOB MPLAYER_FFMPEG_DYLIBS "${MPLAYER_FFMPEG}/lib/lib*.*.dylib")
set(MPLAYER_FFMPEG_LIBS)
foreach(lib avformat avcodec swscale swresample avutil)
    file(GLOB found "${MPLAYER_FFMPEG}/lib/lib${lib}.[0-9]*.dylib")
    list(LENGTH found count)
    if(count EQUAL 1)
        file(SIZE "${found}" size)
    endif()
    if(NOT count EQUAL 1 OR size EQUAL 0)
        message(FATAL_ERROR "FFmpeg is missing or damaged (lib${lib}); run tools/build-ffmpeg.sh (build.sh does this automatically).")
    endif()
    list(APPEND MPLAYER_FFMPEG_LIBS "${found}")
endforeach()

add_library(mplayer-ffplayer STATIC src/FFPlayer.mm)
target_compile_options(mplayer-ffplayer PRIVATE -Wall -Wextra -fobjc-arc)
target_include_directories(mplayer-ffplayer SYSTEM PUBLIC "${MPLAYER_FFMPEG}/include")
target_link_libraries(mplayer-ffplayer PUBLIC ${MPLAYER_FFMPEG_LIBS}
    "-framework AVFoundation" "-framework CoreMedia" "-framework CoreVideo" "-framework VideoToolbox")

add_executable(mplayer MACOSX_BUNDLE
    src/main.mm
    src/MPlayerApp.mm
    src/HelpWindow.mm
    src/FormatProbe.mm
    "${MPLAYER_ICON}"
)

target_compile_options(mplayer PRIVATE -Wall -Wextra -fobjc-arc)
target_compile_definitions(mplayer PRIVATE MPLAYER_VERSION="${PROJECT_VERSION}")
target_include_directories(mplayer PRIVATE
    "${CMAKE_SOURCE_DIR}/third_party/taglib/taglib"
    "${CMAKE_SOURCE_DIR}/third_party/taglib/taglib/toolkit"
    "${CMAKE_BINARY_DIR}/third_party/taglib"
)
target_link_libraries(mplayer PRIVATE
    tag
    mplayer-ffplayer
    "-framework Cocoa"
    "-framework AVFoundation"
    "-framework CoreMedia"
    "-framework UniformTypeIdentifiers"
)

set_target_properties(mplayer PROPERTIES
    XCODE_ATTRIBUTE_CLANG_ENABLE_OBJC_ARC YES
    XCODE_GENERATE_SCHEME YES
    MACOSX_BUNDLE_BUNDLE_NAME "MPlayer"
    MACOSX_BUNDLE_GUI_IDENTIFIER "org.tianwang.mplayer"
    MACOSX_BUNDLE_BUNDLE_VERSION "${PROJECT_VERSION}"
    MACOSX_BUNDLE_SHORT_VERSION_STRING "${PROJECT_VERSION}"
    MACOSX_BUNDLE_COPYRIGHT "Copyright (c) Tian Wang"
    MACOSX_BUNDLE_ICON_FILE "MPlayer.icns"
    MACOSX_BUNDLE_INFO_PLIST "${CMAKE_SOURCE_DIR}/src/Info.plist.in"
    BUILD_WITH_INSTALL_RPATH TRUE
    INSTALL_RPATH "@executable_path/../Frameworks"
)

set_source_files_properties("${MPLAYER_ICON}" PROPERTIES
    GENERATED TRUE
    MACOSX_PACKAGE_LOCATION "Resources"
)
# Relinking reruns the POST_BUILD signing; without it a changed icon would leave the bundle seal invalid.
set_property(TARGET mplayer APPEND PROPERTY LINK_DEPENDS "${MPLAYER_ICON}")

add_custom_command(TARGET mplayer POST_BUILD
    COMMAND "${CMAKE_COMMAND}" -E make_directory "$<TARGET_BUNDLE_CONTENT_DIR:mplayer>/Frameworks"
    COMMAND "${CMAKE_COMMAND}" -E copy ${MPLAYER_FFMPEG_DYLIBS} "$<TARGET_BUNDLE_CONTENT_DIR:mplayer>/Frameworks/"
    COMMAND /usr/bin/codesign --force --deep --sign - "$<TARGET_BUNDLE_DIR:mplayer>"
    # Finder shows the bundle directory's date, which a relink does not change.
    COMMAND touch "$<TARGET_BUNDLE_DIR:mplayer>"
    COMMENT "Ad-hoc signing MPlayer application bundle"
    VERBATIM
)

option(MPLAYER_BUILD_TESTS "Build MPlayer UI regression tests" OFF)
if(MPLAYER_BUILD_TESTS)
    enable_testing()
    add_executable(mplayer-appearance-tests tests/AppearanceTests.mm src/FormatProbe.mm src/HelpWindow.mm)
    foreach(property COMPILE_OPTIONS COMPILE_DEFINITIONS INCLUDE_DIRECTORIES LINK_LIBRARIES)
        get_target_property(value mplayer ${property})
        set_property(TARGET mplayer-appearance-tests PROPERTY ${property} "${value}")
    endforeach()
    set_target_properties(mplayer-appearance-tests PROPERTIES BUILD_RPATH "${MPLAYER_FFMPEG}/lib")
    add_test(NAME appearance COMMAND mplayer-appearance-tests)
    set_tests_properties(appearance PROPERTIES TIMEOUT 60)
    add_executable(mplayer-editing-tests tests/EditingTests.mm src/FormatProbe.mm src/HelpWindow.mm)
    foreach(property COMPILE_OPTIONS COMPILE_DEFINITIONS INCLUDE_DIRECTORIES LINK_LIBRARIES)
        get_target_property(value mplayer ${property})
        set_property(TARGET mplayer-editing-tests PROPERTY ${property} "${value}")
    endforeach()
    set_target_properties(mplayer-editing-tests PROPERTIES BUILD_RPATH "${MPLAYER_FFMPEG}/lib")
    add_test(NAME editing COMMAND mplayer-editing-tests "${CMAKE_CURRENT_BINARY_DIR}/editing-fixtures")
    set_tests_properties(editing PROPERTIES TIMEOUT 120)
    add_test(NAME icon COMMAND "${MPLAYER_SWIFT_EXECUTABLE}"
        "${CMAKE_SOURCE_DIR}/tests/CheckIcon.swift" "${MPLAYER_ICONSET}")
endif()
