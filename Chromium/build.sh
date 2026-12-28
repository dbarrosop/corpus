#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $(uname -sm) == 'Darwin arm64' ]] || { echo 'Requires Apple Silicon macOS' >&2; exit 1; }

# Official CEF minimal distribution. The wrapper and framework must be the same build.
version='156.0.35+gee5e2fa+chromium-156.0.8078.149'
digest='0e5581353f2afa0dcc514a11e64a69e3b168da04d5e85d92b8c820b69847d6fd'
file="cef_binary_${version}_macosarm64_minimal.tar.xz"
out=.build/cef
dist=$out/dist
mkdir -p "$out"
if ! grep -Fq "#define CEF_VERSION \"$version\"" "$dist/include/cef_version.h" 2>/dev/null; then
    archive="$out/$file"
    if ! echo "$digest  $archive" | shasum -a 256 -c - >/dev/null 2>&1; then
        curl --fail --location --retry 3 "https://cef-builds.spotifycdn.com/${file//+/%2B}" -o "$archive"
    fi
    echo "$digest  $archive" | shasum -a 256 -c -
    rm -rf "$dist" "$out/wrapper"
    mkdir "$dist"
    tar -xf "$archive" --strip-components=1 -C "$dist"
fi

wrapper=$out/wrapper/libcef_dll_wrapper/libcef_dll_wrapper.a
if [[ ! -s "$wrapper" ]]; then
    cmake=${CMAKE:-cmake}
    command -v "$cmake" >/dev/null || { echo 'Install CMake (brew install cmake) or set CMAKE.' >&2; exit 1; }
    "$cmake" -S "$dist" -B "$out/wrapper" -G 'Unix Makefiles' -DCMAKE_BUILD_TYPE=Release \
        -DPROJECT_ARCH=arm64 -DUSE_SANDBOX=ON -DCMAKE_OSX_SYSROOT="$(xcrun --show-sdk-path)"
    "$cmake" --build "$out/wrapper" --target libcef_dll_wrapper -j "${JOBS:-8}"
fi

# The sandboxed CEF subprocesses use the same binary under role-specific names.
helper=$out/helper
if [[ ! -s $helper || Chromium/Helper.cc -nt $helper || $wrapper -nt $helper || Chromium/build.sh -nt $helper ]]; then
    xcrun clang++ -I"$dist" -mmacosx-version-min=15.0 -std=c++20 -DCEF_USE_SANDBOX \
        -DNDEBUG -O2 -fno-rtti -fno-exceptions Chromium/Helper.cc "$wrapper" \
        -framework Cocoa -framework IOSurface -o "$helper"
fi
