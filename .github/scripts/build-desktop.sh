#!/usr/bin/env bash
set -euo pipefail

archive="fungi-app-$PLATFORM.tar.gz"
case "$PLATFORM" in
  linux-x86_64)
    flutter config --enable-linux-desktop
    scripts/build_linux_dist.sh --channel "$DIST_CHANNEL" --target-platform linux-x64
    tar -czf "$archive" -C build/linux/x64/release/bundle .
    ;;
  macos-*)
    flutter config --enable-macos-desktop
    if [[ "$PLATFORM" == macos-x86_64 ]]; then
      scripts/build_macos_dist.sh --channel "$DIST_CHANNEL" --config-only
      (cd macos && pod install)
      xcodebuild -workspace macos/Runner.xcworkspace -scheme Runner \
        -configuration Release -destination 'generic/platform=macOS' \
        -derivedDataPath build/macos-x86_64 FUNGI_CORE_ARCH=x86_64 \
        ARCHS=x86_64 ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO \
        CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""
      products=build/macos-x86_64/Build/Products/Release
    else
      FUNGI_CORE_ARCH=aarch64 scripts/build_macos_dist.sh --channel "$DIST_CHANNEL"
      products=build/macos/Build/Products/Release
    fi
    name=Fungi
    if [[ "$DIST_CHANNEL" == nightly ]]; then name="Fungi Dev"; fi
    COPYFILE_DISABLE=1 tar -czf "$archive" -C "$products" "$name.app"
    ;;
  windows-x86_64)
    flutter config --enable-windows-desktop
    scripts/build_windows_dist.sh --channel "$DIST_CHANNEL"
    tar -czf "$archive" -C build/windows/x64/runner/Release .
    ;;
  *) exit 64 ;;
esac
