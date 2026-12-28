import Foundation
import CryptoKit

struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

let fm = FileManager.default
let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Apple Backup Manager")
let engines = support.appendingPathComponent("Moteurs")
func privateFolder(_ u: URL) throws {
    try fm.createDirectory(at: u, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard try u.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { throw Failure("Lien symbolique refusé.") }
    try fm.setAttributes([.posixPermissions:0o700], ofItemAtPath:u.path)
}
func tool(_ name:String) -> URL {
    engines.appendingPathComponent("USB/" + name)
}
func run(_ u:URL, _ args:[String]) throws -> String {
    let p = Process(), out = Pipe()
    p.executableURL = u
    p.arguments = args
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = out
    p.standardError = out
    try p.run()
    let bytes = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw Failure("\(u.lastPathComponent) a échoué (code \(p.terminationStatus)).") }
    return String(decoding: bytes, as: UTF8.self)
}
func systemTool(_ name:String, _ args:[String]) throws -> String {
    try run(URL(fileURLWithPath:"/usr/bin/"+name),args)
}

struct Installer {
    typealias JSON = [String:Any]
    let report: @Sendable (String)->Void
    let network = URLSession(configuration: .ephemeral)
    func fetch(_ url:String, token:String? = nil) async throws -> Data {
        guard let link = URL(string:url), link.scheme == "https" else { throw Failure("Adresse invalide.") }
        var request = URLRequest(url:link, timeoutInterval:90)
        request.setValue("AppleBackupManager/1.6", forHTTPHeaderField:"User-Agent")
        if let token { request.setValue("Bearer "+token, forHTTPHeaderField:"Authorization") }
        let (data, reply) = try await network.data(for:request)
        let code = (reply as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200, reply.url?.scheme == "https" else { throw Failure("\(link.host ?? "") • HTTP \(code). Réessayez plus tard.") }
        return data
    }
    func json(_ url:String) async throws -> JSON {
        guard let data = try JSONSerialization.jsonObject(with: try await fetch(url)) as? JSON else { throw Failure("Catalogue illisible.") }
        return data
    }
    func checked(_ data:Data, _ expected:String, _ dest:URL) throws {
        let digest = SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()
        guard digest == expected else { throw Failure("Somme SHA-256 incorrecte. Installation interrompue.") }
        try data.write(to:dest,options:.withoutOverwriting)
    }
    func usb(_ stage:URL) async throws {
        let unpack = stage.appendingPathComponent("Paquets")
        try privateFolder(unpack)
        var pending = ["libimobiledevice"], seen = Set<String>(), record = ""
        let commands = ["idevice_id","ideviceinfo","idevicepair","idevicebackup2"]
        var items = [URL]()
        while let package = pending.popLast() {
            if package == "ca-certificates" { continue }
            if !seen.insert(package).inserted { continue }
            guard package.range(of:#"^[a-z0-9@+_.-]+$"#,options:.regularExpression) != nil, seen.count < 24 else { throw Failure("Dépendance inconnue.") }
            report("\(package) • Catalogue Homebrew")
            let meta = try await json("https://formulae.brew.sh/api/formula/\(package).json")
            guard let stable = (meta["versions"] as? JSON)?["stable"] as? String,
                  let files = ((meta["bottle"] as? JSON)?["stable"] as? JSON)?["files"] as? JSON,
                  let bottle = ["arm64_tahoe","arm64_sequoia","arm64_sonoma"].compactMap({files[$0] as? JSON}).first,
                  let hash = bottle["sha256"] as? String, let url = bottle["url"] as? String,
                  url.hasPrefix("https://ghcr.io/v2/homebrew/core/"),url.hasSuffix("sha256:"+hash),
                  let repo = url.components(separatedBy:"/blobs/").first?.components(separatedBy:"/v2/").last
            else { throw Failure("Paquet ARM64 introuvable pour \(package).") }
            if package == "libimobiledevice" && stable != "1.4.0" { throw Failure("Version USB \(stable) non validée.") }
            record += "\(package) \(stable) \(meta["license"] as? String ?? "") \(hash)\n"
            pending += meta["dependencies"] as? [String] ?? []
            report("\(package) \(stable) • Téléchargement et contrôle")
            let auth = try await json("https://ghcr.io/token?service=ghcr.io&scope=repository:\(repo):pull")
            guard let token = auth["token"] as? String else { throw Failure("Registre Homebrew indisponible.") }
            let tar = stage.appendingPathComponent("paquet.tar.gz")
            try checked(try await fetch(url,token:token), hash, tar)
            _ = try systemTool("tar",["-xzf",tar.path,"-C",unpack.path])
            try fm.removeItem(at:tar)
            let root = unpack.appendingPathComponent(package)
            guard let dir = try fm.contentsOfDirectory(at:root,includingPropertiesForKeys:nil).first else { throw Failure("Archive vide.") }
            let notices = stage.appendingPathComponent("Licences/"+package)
            try privateFolder(notices)
            for url in try fm.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil) {
                if ["LICENSE","COPYING","COPYRIGHT","LICENCE","NOTICE","AUTHORS"].contains(where:url.lastPathComponent.uppercased().hasPrefix) { try fm.copyItem(at:url,to:notices.appendingPathComponent(url.lastPathComponent)) }
            }
            var sources = (try? fm.contentsOfDirectory(at:dir.appendingPathComponent("lib"),includingPropertiesForKeys:nil))?.filter{$0.pathExtension == "dylib"} ?? []
            if package == "libimobiledevice" { sources += commands.map{dir.appendingPathComponent("bin/"+$0)} }
            for src in sources {
                let real = src.resolvingSymlinksInPath()
                guard real.path.hasPrefix(unpack.path+"/") else { throw Failure("Référence externe refusée.") }
                let dst = stage.appendingPathComponent(src.lastPathComponent)
                if real.lastPathComponent != src.lastPathComponent {
                    try fm.createSymbolicLink(atPath:dst.path,withDestinationPath:real.lastPathComponent)
                } else {
                    try fm.copyItem(at:src,to:dst)
                    try fm.setAttributes([.posixPermissions:0o700], ofItemAtPath:dst.path)
                    items.append(dst)
                }
            }
        }
        report("Liaison des bibliothèques ARM64")
        for file in items {
            let refs = try systemTool("otool",["-L",file.path]).split(separator:"\n").dropFirst()
            var changes:[String] = []
            if file.pathExtension == "dylib" { changes += ["-id","@loader_path/"+file.lastPathComponent] }
            for line in refs {
                let ref = String(line).components(separatedBy:" (compatibility")[0].trimmingCharacters(in:.whitespaces)
                if ref.hasPrefix("/usr/lib/") || ref.hasPrefix("/System/") { continue }
                let lib = (ref as NSString).lastPathComponent
                if lib == file.lastPathComponent { continue }
                guard fm.fileExists(atPath:stage.appendingPathComponent(lib).path) else { throw Failure("Bibliothèque manquante pour \(file.lastPathComponent) • \(lib)") }
                changes += ["-change",ref,"@loader_path/"+lib]
            }
            if !changes.isEmpty { _ = try systemTool("install_name_tool",changes+[file.path]) }
            _ = try systemTool("codesign",["--force","--sign","-",file.path])
        }
        try fm.removeItem(at:unpack)
        for cmd in commands {
            guard try run(stage.appendingPathComponent(cmd),["--version"]).contains("1.4.0") else { throw Failure("Contrôle de \(cmd) impossible.") }
        }
        try record.write(to:stage.appendingPathComponent("versions.txt"),atomically:true,encoding:.utf8)
    }
    func installUSB() async throws {
        try privateFolder(support)
        try privateFolder(engines)
        let stage = engines.appendingPathComponent(".installation-"+UUID().uuidString)
        let dest = engines.appendingPathComponent("USB")
        try privateFolder(stage)
        defer { if fm.fileExists(atPath:stage.path) { try? fm.removeItem(at:stage) } }
        try await usb(stage)
        if fm.fileExists(atPath:dest.path) {
            guard stage.path.withCString({a in dest.path.withCString{b in renamex_np(a,b,UInt32(RENAME_SWAP))}}) == 0 else { throw Failure("Mise à jour impossible. Version précédente conservée.") }
        } else { try fm.moveItem(at:stage,to:dest) }
    }
}
