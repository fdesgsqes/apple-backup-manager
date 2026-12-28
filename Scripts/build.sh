#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
source Scripts/env.sh
app="Apple Backup Manager.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/fr.lproj" .build/AppIcon.iconset
if [ ! -f Resources/AppIcon.icns ] || [ Scripts/Icon.swift -nt Resources/AppIcon.icns ]; then
 swift Scripts/Icon.swift
 /usr/bin/python3 Scripts/IconPack.py
fi
cp Resources/AppIcon.icns "$app/Contents/Resources/"
cp Resources/Info.plist "$app/Contents/"
swiftc -swift-version 5 -target arm64-apple-macosx14.0 -parse-as-library -O -whole-module-optimization -module-name BackupManager Sources/*.swift -o "$app/Contents/MacOS/BackupManager"
codesign --force -s - "$app"
codesign --verify --strict --verbose=2 "$app"
file "$app/Contents/MacOS/BackupManager"
du -sh "$app"
