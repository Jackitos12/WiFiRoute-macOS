#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -f "$tmp/check"; rmdir "$tmp"' EXIT
swiftc -target arm64-apple-macosx14.0 -enable-bare-slash-regex Source/Core.swift Source/Updates.swift Source/Installer.swift Tests/InstallTests.swift Tests/UpdateTests.swift Tests/main.swift -o "$tmp/check"
"$tmp/check"
