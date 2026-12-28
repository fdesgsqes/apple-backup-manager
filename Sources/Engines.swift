import Foundation
import IOKit
import Darwin

struct Phone:Identifiable,Equatable {
    let id:String
    var name = "iPhone", model = "", ios = ""
    var paired = false, capacity:Int64?, used:Int64?, encrypted:Bool?
    var state:String { paired ? "Jumelé" : "Déverrouillez l’iPhone et confirmez la confiance" }
    static func detect() throws -> [Phone] {
        let ids = try run(tool("idevice_id"),["-l"]).split(whereSeparator:\.isNewline).map(String.init).filter(validID)
        return ids.map { id in
            var phone = Phone(id:id)
            func value(_ key:String,_ domain:String? = nil)->String? {
                let args = ["-u",id] + (domain.map{["-q",$0]} ?? []) + ["-k",key]
                guard let s = try? run(tool("ideviceinfo"),args).trimmingCharacters(in:.whitespacesAndNewlines), !s.isEmpty else { return nil }
                return s
            }
            phone.paired = (try? run(tool("idevicepair"),["-u",id,"validate"]).contains("SUCCESS")) == true
            guard phone.paired else { return phone }
            phone.name = value("DeviceName") ?? "iPhone"
            phone.model = value("ProductType") ?? ""
            phone.ios = value("ProductVersion") ?? ""
            phone.capacity = value("TotalDiskCapacity","com.apple.disk_usage").flatMap(Int64.init)
            if let total = phone.capacity, let free = value("TotalDataAvailable","com.apple.disk_usage").flatMap(Int64.init), free <= total { phone.used = total-free }
            phone.encrypted = value("WillEncrypt","com.apple.mobile.backup")?.lowercased().flatBool
            return phone
        }
    }
}
private extension String {
    var flatBool:Bool? { ["true","1","yes"].contains(self) ? true : (["false","0","no"].contains(self) ? false:nil) }
}
final class USBObserver {
    var iterators:[io_iterator_t] = []
    let port = IONotificationPortCreate(kIOMainPortDefault)
    let change:()->Void
    init(_ change:@escaping ()->Void) {
        self.change = change
        guard let port else { return }
        IONotificationPortSetDispatchQueue(port,.main)
        for event in [kIOFirstMatchNotification,kIOTerminatedNotification] {
            var it:io_iterator_t = 0
            let result = IOServiceAddMatchingNotification(port,event,IOServiceMatching("IOUSBHostDevice"),{ptr,iter in
                while case let item = IOIteratorNext(iter), item != 0 { IOObjectRelease(item) }
                if let ptr { Unmanaged<USBObserver>.fromOpaque(ptr).takeUnretainedValue().change() }
            },Unmanaged.passUnretained(self).toOpaque(),&it)
            if result == KERN_SUCCESS {
                iterators.append(it)
                while case let item = IOIteratorNext(it), item != 0 { IOObjectRelease(item) }
            }
        }
    }
    deinit {
        if let port { IONotificationPortDestroy(port) }
        iterators.forEach { IOObjectRelease($0) }
    }
}
struct Meter {
    var phase = "Préparation", percent:Double?, files:Int?, file = "", mode = ""
    var bytes:Int64 = 0, success = false, issue:String?
    var batchPercent:Double?
    var batchVolume = ""
    var displayedPercent:Double? {percent ?? batchPercent}
    var isBatch:Bool {percent == nil && batchPercent != nil}
    var progressLabel:String {
        if isBatch {return "Lot en cours"}
        if percent != nil {return "Sauvegarde iOS"}
        return "Total non communiqué par iOS"
    }

    mutating func parseBar(_ line:String) {
        guard line.hasPrefix("["),let pos = line.firstIndex(of:"]") else {return}
        let tail = line[line.index(after:pos)...]
        guard let mark = tail.firstIndex(of:"%"),
              let value = Double(tail[..<mark].trimmingCharacters(in:.whitespaces)),
              value.isFinite,(0...100).contains(value) else {return}
        let suffix = tail[tail.index(after:mark)...].trimmingCharacters(in:.whitespaces)
        if suffix.isEmpty {
            percent = value
            batchPercent = nil; batchVolume = ""
            phase = value == 100 ? "Finalisation" : "Sauvegarde iOS"
        } else if suffix.hasPrefix("("),suffix.hasSuffix(")"),suffix.contains("/"),suffix.count < 90 {
            let pair = suffix.dropFirst().dropLast().split(separator:"/")
            guard pair.count == 2, pair.allSatisfy({$0.contains(where:{$0.isNumber})}) else {return}
            batchPercent = value
            batchVolume = pair.map{$0.trimmingCharacters(in:.whitespaces)}.joined(separator:" / ")
            phase = "Réception des fichiers"
        }
    }
    mutating func parse(_ raw:String) {
        let line = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        let s = line.lowercased()
        if s.contains("full backup mode") { mode = "Complète" }
        if s.contains("incremental backup mode") { mode = "Incrémentale" }
        if s.contains("starting backup") { phase = "Préparation sur l’iPhone" }
        if s.contains("waiting for passcode") { phase = "Entrez le code sur l’iPhone"; percent = nil }
        if s.contains("receiving files") {
            phase = "Réception des fichiers"; batchPercent = nil; batchVolume = ""
        }
        // Les lignes avec volumes décrivent un lot et ne donnent jamais de durée globale.
        parseBar(line)
        if line.hasPrefix("Received "),s.contains(" files from device.") { files = Int(line.split(separator:" ")[1]) }
        if line == "Backup Successful." { success = true; phase = "Contrôle des métadonnées"; percent = nil; batchPercent = nil; batchVolume = "" }
        if s.contains("could not lock") { issue = "iPhone occupé. Attendez la fin de la sauvegarde Finder." }
        if s.contains("could not receive") || s.contains("no device") { issue = "Connexion USB perdue. Rebranchez puis déverrouillez l’iPhone." }
        if s.contains("protocol version") && s.contains("could not") { issue = "Protocole iOS incompatible. Vérifiez les mises à jour." }
        if s.contains("no space left") { issue = "Disque plein. Libérez de l’espace." }
    }
}

// Un seul lecteur consomme les sorties fusionnées. Aucune sortie brute n’est persistée.
final class Runner:@unchecked Sendable {
    private let lock = NSLock()
    private var child:Process?, stopped = false
    var cancelled:Bool { lock.withLock{ stopped } }
    func stop() {
        lock.withLock {
            stopped = true
            if let child,child.isRunning { child.interrupt() }
        }
    }
    func execute(_ exe:URL,_ args:[String],update:@escaping @Sendable(Meter)->Void) throws -> Meter {
        let proc = Process(), out = Pipe()
        proc.executableURL = exe
        proc.arguments = args
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = out
        proc.standardError = out
        proc.environment = ["PATH":"/usr/bin:/bin:/usr/sbin:/sbin","HOME":home.path,"LANG":"fr_FR.UTF-8","LC_ALL":"fr_FR.UTF-8","TMPDIR":NSTemporaryDirectory()]
        try lock.withLock {
            if stopped { throw CancellationError() }
            try proc.run()
            child = proc
        }
        defer { lock.withLock { child = nil } }
        var state = Meter(), data = Data(), last = Date.distantPast
        state.phase = "Dialogue avec l’iPhone"
        update(state)
        while true {
            let chunk = out.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            data.append(chunk)
            while let idx = data.firstIndex(where:{ $0 == 10 || $0 == 13 }) {
                state.parse(String(decoding:data[..<idx],as:UTF8.self))
                data.removeSubrange(...idx)
            }
            if data.count > 16384 { data = Data(data.suffix(2048)) }
            if Date().timeIntervalSince(last) > 0.2 {
                // A carriage return can precede a bar. Display it without waiting for the next one.
                var visible = state
                if !data.isEmpty {visible.parseBar(String(decoding:data,as:UTF8.self).trimmingCharacters(in:.whitespaces))}
                update(visible)
                last = Date()
            }
        }
        state.parse(String(decoding:data,as:UTF8.self))
        proc.waitUntilExit()
        if let issue = state.issue { throw Failure(issue) }
        if cancelled { throw CancellationError() }
        guard proc.terminationStatus == 0, state.success else {
            throw Failure("Sauvegarde non confirmée. Déverrouillez l’iPhone, vérifiez le câble et fermez toute sauvegarde Finder.")
        }
        return state
    }
}
