#!/bin/sh
set -eu
cd "$(dirname "$0")"
app=${1:-../WiFiRoute.app}
mkdir -p "$app/Contents/MacOS"
mkdir -p "$app/Contents/Resources"
partial=$(mktemp)
sh compile-icon.sh "$app/Contents/Resources" "$partial" > /dev/null
swiftc -target arm64-apple-macosx14.0 -module-cache-path "${TMPDIR:-/tmp}/WiFiRouteCache" -enable-bare-slash-regex Core.swift RouteWatch.swift Updates.swift Installer.swift RouteMenu.swift SiteListSize.swift Reachability.swift PageLinks.swift SiteGroups.swift ChangeDetector.swift EventLog.swift SiteArchive.swift Language.swift RecoveryPolicy.swift SupportLog.swift HealthMonitor.swift WakeRefresh.swift HealthViews.swift Guide.swift CheckView.swift GroupTools.swift StartupSettings.swift EventWindow.swift BackupSettings.swift Appearance.swift RecoveryService.swift RecoverySettings.swift SupportWindow.swift Help.swift App.swift -o "$app/Contents/MacOS/WiFiRoute"
python3 release.py "$app/Contents" "${2:-}"
codesign --force --options runtime --sign - "$app"
codesign --verify --strict "$app"
cp "$app/Contents/Resources/History.json" History.json
cp "$app/Contents/Info.plist" Info.plist
