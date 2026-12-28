#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
source Scripts/env.sh
swiftc -swift-version 5 -parse-as-library Sources/{Engines,Storage,Installer,FinderBackup,Transfer,PhotoSchedule,PhotoMirror,PhotoSession,PhotoExport}.swift Tests/Core.swift -o .build/tests
.build/tests
swiftc -swift-version 5 -parse-as-library Sources/{Engines,Storage,Installer,FinderBackup,Transfer,PhotoSchedule,PhotoMirror,PhotoSession,PhotoExport}.swift Tests/Robustesse.swift -o .build/robustesse
.build/robustesse
swiftc -swift-version 5 -parse-as-library Sources/{Engines,Storage,Installer,FinderBackup,Transfer,PhotoSchedule,PhotoMirror,PhotoSession,PhotoExport}.swift Tests/FinderBackupTests.swift -o .build/tests-finder
.build/tests-finder
swiftc -swift-version 5 -parse-as-library Sources/{Engines,Storage,Installer,FinderBackup,Transfer,PhotoSchedule,PhotoMirror,PhotoSession,PhotoExport}.swift Tests/Memory.swift -o .build/tests-memory
.build/tests-memory
swiftc -swift-version 5 -parse-as-library Sources/{Engines,Storage,Installer,FinderBackup,Transfer,PhotoSchedule,PhotoMirror,PhotoSession,PhotoExport}.swift Tests/PhotoTests.swift -o .build/tests-photos
.build/tests-photos
swiftc -swift-version 5 -parse-as-library Sources/{Engines,Storage,Installer,FinderBackup,Transfer,PhotoSchedule,PhotoMirror,PhotoSession,PhotoExport}.swift Tests/PhotoSessionTests.swift -o .build/tests-veille
.build/tests-veille
swiftc -swift-version 5 -parse-as-library Sources/{Engines,Storage,Installer,FinderBackup,Transfer,PhotoSchedule,PhotoMirror,PhotoSession,PhotoExport}.swift Tests/PhotoScheduleTests.swift -o .build/tests-calendrier
.build/tests-calendrier
swiftc -swift-version 5 -parse-as-library Sources/{Engines,Storage,Installer,FinderBackup,Transfer,PhotoSchedule,PhotoMirror,PhotoSession,PhotoExport}.swift Tests/PhotoMirrorTests.swift -o .build/tests-miroir
.build/tests-miroir
