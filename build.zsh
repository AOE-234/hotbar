#!/bin/zsh
# Tests the engine, the scripts and the app, then builds and signs build/Hotbar.app. Any warning stops it.
set -e
cd "${0:A:h}"
A="build/Hotbar.app"
S=(swiftc -O -swift-version 5 -target arm64-apple-macosx27.0 -warnings-as-errors)
rm -rf "$A"      # or files from an earlier build would be carried along
mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources"
cp app/Info.plist "$A/Contents/Info.plist"
cp logo/Hotbar.icns "$A/Contents/Resources/"
(cd core && cargo build --release --quiet && cargo test --quiet && cargo clippy --quiet --all-targets -- -D warnings)
clang -O2 -Wall -Wextra -Werror -fobjc-arc -mmacosx-version-min=27.0 -include app/core.h -c app/ColorMode.m -o build/ColorMode.o
clang -O2 -Wall -Wextra -Werror -mmacosx-version-min=27.0 -include app/core.h -c app/Signals.c -o build/Signals.o
$S booster/booster.swift -o "$A/Contents/Resources/gaming-net-guard"
booster/check.zsh
./install-check.zsh
# No time stamp, so the same booster always comes out identical and is not offered as an update.
codesign --force --timestamp=none --sign - "$A/Contents/Resources/gaming-net-guard"
# The installer and the booster's fingerprint go into the program itself: with the password, only these count.
printf %s "$(/sbin/sha256 -q "$A/Contents/Resources/gaming-net-guard")" > build/booster.sum
$S -j${CARGO_BUILD_JOBS:-6} -import-objc-header app/core.h app/*.swift core/target/release/libdisplay_core.a build/ColorMode.o build/Signals.o -framework QuartzCore -Xlinker -dead_strip \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker installer -Xlinker booster/install.sh -Xlinker -sectcreate -Xlinker __TEXT -Xlinker booster_sum -Xlinker build/booster.sum -o "$A/Contents/MacOS/Hotbar"
# Earlier, a program from outside set the mouse for games, with Hotbar's permissions. Never again.
if grep -aq mouse-linear-hid "$A/Contents/MacOS/Hotbar"; then echo "FAIL the app names the old mouse program"; exit 1; fi
codesign --force --options runtime --sign "Apple Development" "$A"
codesign --verify --strict "$A"
"$A/Contents/MacOS/Hotbar" --check-keys
# What the user would meet after an install. Either may be wanted, so this only says it.
T="$HOME/Applications/Hotbar.app"; B=/usr/local/libexec/roblox-lag-guard/gaming-net-guard
who() { codesign -d -r- "$1" 2>/dev/null }
[[ ! -d "$T" || "$(who "$T")" == "$(who "$A")" ]] || echo "Note: macOS sees this build as a different app from the installed one, so you will have to grant its permissions again."
[[ ! -f "$B" ]] || cmp -s "$B" "$A/Contents/Resources/gaming-net-guard" || echo "Note: the Wi-Fi lag helper differs from the installed one, so Settings will offer \"Update…\", which needs your Mac password."
echo built
