#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -f "$tmp/check"; rmdir "$tmp"' EXIT
swiftc -target arm64-apple-macosx14.0 -enable-bare-slash-regex Source/Core.swift Source/SiteListSize.swift Source/Reachability.swift Source/PageLinks.swift Source/SiteGroups.swift Source/ChangeDetector.swift Source/EventLog.swift Source/SiteArchive.swift Source/Language.swift Source/RecoveryPolicy.swift Source/SupportLog.swift Source/HealthMonitor.swift Source/WakeRefresh.swift Source/Guide.swift Source/RouteWatch.swift Source/Updates.swift Source/Installer.swift Tests/InstallTests.swift Tests/UpdateTests.swift Tests/RouteWatchTests.swift Tests/GuideTests.swift Tests/WebTests.swift Tests/GroupsTests.swift Tests/ChangeTests.swift Tests/ArchiveTests.swift Tests/RecoveryTests.swift Tests/SupportTests.swift Tests/HealthTests.swift Tests/WakeTests.swift Tests/ServiceWarningTests.swift Tests/main.swift -o "$tmp/check"
"$tmp/check"
