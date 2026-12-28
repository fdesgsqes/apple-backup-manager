import Foundation
@main struct Robustesse {
    static func main() throws {
        let base = URL(fileURLWithPath:fm.currentDirectoryPath).appendingPathComponent(".build/Validation-"+UUID().uuidString)
        try privateFolder(base)
        defer {try? fm.removeItem(at:base)}
        func reject(_ reason:String, _ fn:()throws->Void) {
            do {try fn();fatalError(reason)} catch { print("OK",reason) }
        }
        let noTool = base.appendingPathComponent("moteur-inexistant")
        reject("exécutable manquant"){ _ = try run(noTool,[]) }
        reject("téléchargement corrompu"){ try Installer(report:{_ in}).checked(Data([0]),"incorrect",noTool) }
        let errors = ["No space left on device","Could not receive from mobilebackup2","Could not lock file","Could not perform backup protocol version exchange"]
        for line in errors {
            var meter = Meter()
            meter.parse(line)
            precondition(meter.issue != nil && !meter.success)
            print("OK",line)
        }
        var meter = Meter()
        meter.parse("*** Waiting for passcode to be entered on the device ***")
        precondition(meter.percent==nil && meter.phase.contains("code"))
        print("OK déverrouillage demandé")
        let file = base.appendingPathComponent("archive.json")
        try Data([0]).write(to:file)
        reject("état corrompu refusé"){ _ = try Archive.load(file) }
        let alias = base.appendingPathComponent("alias")
        try fm.createSymbolicLink(at:alias,withDestinationURL:base)
        reject("destination symbolique"){ _ = try checkDestination(alias) }
    }
}
