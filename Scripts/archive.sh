#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
dest=Apple-Backup-Manager-Sources-1.6.zip
test ! -e "$dest"
COPYFILE_DISABLE=1 /usr/bin/zip -Xq -r "$dest" AppleBackupManager.xcodeproj Sources Resources Scripts Tests Notices README.md -x 'Notices/iCloudPD.*' '*/.DS_Store' '*/xcuserdata/*' '*__pycache__*'
/usr/bin/unzip -tq "$dest"
