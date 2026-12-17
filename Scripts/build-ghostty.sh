#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Ghostty 1.4.0. The full embedded runtime has a revision-specific C ABI.
revision=83fb95624b0439ee660c2679b43b38c8b63769cd
zig=zig-aarch64-macos-0.17.1
[[ $(uname -sm) == 'Darwin arm64' ]] || { echo 'Requires Apple Silicon macOS' >&2; exit 1; }
key=$(shasum -a 256 Scripts/build-ghostty.sh | cut -d' ' -f1)
mkdir -p .build
cd .build
src=ghostty-src
if [[ -f ghostty.key && $(cat ghostty.key) == "$key" && -f $src/macos/GhosttyKit.xcframework/Info.plist && -f $src/zig-out/share/terminfo/78/xterm-ghostty ]]; then
    exit 0
fi
xcrun -sdk macosx metal -v || { echo 'Run xcodebuild -downloadComponent MetalToolchain' >&2; exit 1; }

fetch() {
    local url=$1 file=$2 digest=$3
    if ! echo "$digest  $file" | shasum -a 256 -c - >/dev/null 2>&1; then
        curl --fail --location --retry 3 "$url" -o "$file"
        echo "$digest  $file" | shasum -a 256 -c -
    fi
}
fetch "https://ziglang.org/download/0.17.1/$zig.tar.xz" zig.tar.xz \
    75f1bc7a1e9852f17ec9a0c1895f767c4ec56d46bc8a834920eece1d0359dd8d
fetch "https://codeload.github.com/ghostty-org/ghostty/tar.gz/$revision" ghostty.tar.gz \
    7759929eadaddf602d6fd5ad6b3403d854b91b7083975cd984bb525bc8275187
rm -rf "$src" "$zig"
tar -xJf zig.tar.xz
mkdir "$src"
tar -xzf ghostty.tar.gz --strip-components=1 -C "$src"
export PATH="$PWD/$zig:$PATH"
(
    cd "$src"
    zig build -Dversion-string=1.4.0 -Doptimize=fast -Demit-xcframework=true \
        -Dxcframework-target=native -Demit-macos-app=false -Demit-docs=false \
        -Dsentry=false -Di18n=false
)
test -f "$src/macos/GhosttyKit.xcframework/Info.plist"
test -f "$src/zig-out/share/terminfo/78/xterm-ghostty"
echo "$key" > ghostty.key
