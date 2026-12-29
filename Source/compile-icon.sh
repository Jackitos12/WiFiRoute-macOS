#!/bin/sh
set -eu
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcrun actool Orbit.icon --compile "$1" --platform macosx --minimum-deployment-target 14.0 --app-icon Orbit --output-partial-info-plist "$2"
