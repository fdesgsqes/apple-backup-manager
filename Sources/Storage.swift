import Foundation
import Darwin

let home = fm.homeDirectoryForCurrentUser
let pictures = fm.urls(for:.picturesDirectory,in:.userDomainMask)[0]
let defaultPhotos = pictures.appendingPathComponent("Photo Backups")
let defaultUSB = home.appendingPathComponent("iPhone Backups")
let reserve:Int64 = 2_000_000_000

func sizeText(_ n:Int64?) -> String {
    guard let n else { return "—" }
    return ByteCountFormatter.string(fromByteCount:n,countStyle:.file)
}
func dateText(_ d: Date?) -> String {
    guard let d else { return "Aucune" }
    return d.formatted(.dateTime.day().month(.abbreviated).year().hour().minute().second().locale(Locale(identifier:"fr_FR")))
}
func freeBytes(_ url:URL) -> Int64? {
    guard let info = try? fm.attributesOfFileSystem(forPath:url.path) else { return nil }
    return (info[.systemFreeSize] as? NSNumber)?.int64Value
}
func checkDestination(_ url:URL, minimum:Int64 = reserve) throws -> Int64 {
    var dir:ObjCBool = false
    guard fm.fileExists(atPath:url.path,isDirectory:&dir),dir.boolValue,
          fm.isReadableFile(atPath:url.path),fm.isWritableFile(atPath:url.path),
          (try? url.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) == false else {
        throw Failure("Dossier indisponible. Rebranchez le disque ou vérifiez les droits d’accès.")
    }
    guard let space = freeBytes(url),space > minimum else { throw Failure("Espace disque insuffisant ou inconnu. Libérez de la place avant de reprendre.") }
    return space
}
func overlaps(_ a:URL,_ b:URL) -> Bool {
    let x = a.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()+"/"
    let y = b.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()+"/"
    return x.hasPrefix(y) || y.hasPrefix(x)
}
enum Layout:String, Codable,CaseIterable {
    case months = "Année et mois", days = "Année, mois et jour", years = "Année", flat = "Dossier unique"
    var format:String {
        switch self {
        case .months: return "yyyy/MM - MMMM"
        case .days: return "yyyy/MM - MMMM/dd"
        case .years: return "yyyy"
        case .flat: return ""
        }
    }
}
enum Media:String,Codable,CaseIterable {
    case all = "Photos et vidéos", photos = "Photos et Live Photos", videos = "Vidéos seules"
}
struct Preferences: Codable {
    var photos = defaultPhotos.path, phone = defaultUSB.path
    var layout = Layout.months, media = Media.all
    var minutes = 5 // Preserved for reading an archive with version 1.4.
    var photoSchedule:PhotoSchedule? = PhotoSchedule()
    var autoCloud = true, autoUSB = false, delay = 15, hours = 24
    var publishForFinder:Bool?
    var finderEnabled:Bool { publishForFinder ?? true }
    var authorized = [String:String]()
    var encryptedOnly = false, notify = false, appearance = "Système"
    var approvedCloud = false, nextTry = Date.distantPast
    var nativePhotos:Bool? = true
    var mirrorID:UUID?
    var failures = 0
    var photoURL:URL { URL(fileURLWithPath:photos,isDirectory:true) }
    var usbURL:URL { URL(fileURLWithPath:phone,isDirectory:true) }
}
struct Totals:Codable {
    var photos = 0, videos = 0, bytes:Int64 = 0
    var count:Int { photos+videos }
    var date = Date()
    var path = ""
}
enum Job:String,Codable,CaseIterable {
    var label:String {
        switch self {
        case .auth:return "Ancienne connexion iCloud"
        case .sample:return "Essai Photos"
        case .sync:return "Sauvegarde Photos"
        default:return rawValue
        }
    }
    case photoIndex = "Suivi des suppressions", auth = "Connexion iCloud", sample = "Essai iCloud", sync = "Photos iCloud", backup = "Sauvegarde iPhone", finder = "Copie pour le Finder"
}
struct Entry:Identifiable,Codable {
    var id = UUID(), start = Date(), end:Date?
    var job:Job, device:String = "", udid:String = "", path:String = ""
    var result = "En cours", detail = "", mode = ""
    var bytes:Int64?, transferred:Int64?, files:Int?, encrypted:Bool?
    var success:Bool { result == "Réussite" }
    var duration:String { String(format:"%.0f s",(end ?? Date()).timeIntervalSince(start)) }
}
struct Archive:Codable {
    var prefs = Preferences(), history = [Entry](), totals:Totals?
    func save(to file:URL) throws {
        let data = try JSONEncoder().encode(self)
        try data.write(to:file,options:.atomic)
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
    }
    static func load(_ file:URL) throws -> Archive {
        if !fm.fileExists(atPath:file.path) { return Archive() }
        var a = try JSONDecoder().decode(Archive.self,from:Data(contentsOf:file))
        if a.prefs.photoSchedule == nil {a.prefs.setPhotoSchedule(PhotoSchedule())}
        // Old approvals only applied to the previous account-based source.
        if a.prefs.nativePhotos != true {
            a.prefs.approvedCloud = false
            a.prefs.nativePhotos = true
            a.prefs.nextTry = .distantPast
            a.prefs.failures = 0
        }
        for i in a.history.indices where a.history[i].end == nil {
            a.history[i].result = "Interrompue"
            a.history[i].detail = "L’application s’est arrêtée avant la vérification."
            a.history[i].end = a.history[i].start
        }
        return a
    }
}
func scan(_ root:URL, media:Bool) throws -> Totals {
    let videos = Set(["mov","mp4","m4v","avi","3gp","mpg","mpeg","mts","mkv","webm"])
    let images = Set(["jpg","jpeg","heic","cr3","srw","rwl","x3f","jpe","hif","jp2","jpf","mos","fff","iiq","3fr","erf","mrw","heif","png","dng","raw","nef","cr2","arw","rw2","raf","orf","tif","tiff","gif","bmp","webp","avif","pef","jxl"])
    let keys:Set<URLResourceKey> = [.isRegularFileKey,.isSymbolicLinkKey,.fileAllocatedSizeKey,.fileSizeKey]
    var stats = Totals(), failed = false
    stats.path = root.path
    guard let e = fm.enumerator(at:root,includingPropertiesForKeys:Array(keys),options:media ? [.skipsHiddenFiles]:[],errorHandler:{_,_ in failed = true; return false}) else {throw Failure("Lecture du dossier impossible.")}
    while let u = e.nextObject() as? URL {
        try Task.checkCancellation()
        let info = try u.resourceValues(forKeys:keys)
        if info.isSymbolicLink == true { throw Failure("Lien symbolique détecté. Choisissez un dossier distinct et sans liens.") }
        guard info.isRegularFile == true else { continue }
        let ext = u.pathExtension.lowercased()
        if videos.contains(ext) { stats.videos += 1 }
        else if !media || images.contains(ext) { stats.photos += 1 }
        else { continue }
        stats.bytes += Int64(media ? info.fileSize ?? 0 : info.fileAllocatedSize ?? info.fileSize ?? 0)
    }
    if failed { throw Failure("Lecture incomplète du dossier.") }
    return stats
}
func validID(_ id:String)->Bool { id.range(of:#"^(?:[a-fA-F0-9]{40}|[a-fA-F0-9]{8}-[a-fA-F0-9]{16})$"#,options:.regularExpression) != nil }
struct Snapshot {
    let encrypted:Bool
    let modified:Date
    static func read(_ dir:URL,id:String) throws -> Snapshot {
        let invalid = Failure("Sauvegarde non validée. Vérifiez le disque et les fichiers de contrôle.")
        func plist(_ name:String) throws -> [String:Any] {
            let f = dir.appendingPathComponent(name+".plist")
            guard (try? f.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) == false,
                  let d = try? Data(contentsOf:f),let dict = try? PropertyListSerialization.propertyList(from:d,format:nil) as? [String:Any] else { throw invalid }
            return dict
        }
        let status = try plist("Status"), info = try plist("Info"),manifest = try plist("Manifest")
        let db = dir.appendingPathComponent("Manifest.db")
        guard status["SnapshotState"] as? String == "finished",
              let date = status["Date"] as? Date,
              let source = info["Target Identifier"] as? String ?? info["Unique Identifier"] as? String,
              source.lowercased() == id.lowercased(), let encrypted = manifest["IsEncrypted"] as? Bool,
              let attrs = try? db.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey,.isSymbolicLinkKey]), attrs.isSymbolicLink == false,
              attrs.isRegularFile == true, (attrs.fileSize ?? 0)>0 else {throw invalid}
        return Snapshot(encrypted:encrypted,modified:date)
    }
}

// Le moteur ne reçoit que le dossier de préparation. L’ancienne copie reste intacte.
struct Transaction {
    let parent, stage, current, candidate:URL
    let id:String
    let previous:Snapshot?
    let full:Bool
    init(_ root:URL,_ id:String,force:Bool) throws {
        guard !overlaps(root,mobileSync) else {throw Failure("Conservez les versions locales hors de MobileSync.")}
        guard validID(id) else { throw Failure("Identifiant USB invalide.") }
        _ = try checkDestination(root)
        self.id = id
        parent = root
        current = root.appendingPathComponent(id)
        stage = root.appendingPathComponent(".abm-"+UUID().uuidString)
        candidate = stage.appendingPathComponent(id)
        if fm.fileExists(atPath:current.path) {
            guard try current.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink == false else { throw Failure("Dossier iPhone non sécurisé.") }
            previous = try Snapshot.read(current,id:id)
        } else { previous = nil }
        full = force || previous == nil
        try privateFolder(stage)
        do {
            if !full {
                _ = try scan(current,media:false)
                guard clonefile(current.path,candidate.path,0) == 0 else {
                    throw Failure("Clonage impossible sur ce disque. Utilisez APFS ou demandez une nouvelle copie complète.")
                }
            }
        } catch { try? fm.removeItem(at:stage); throw error }
    }
    func commit(requireEncryption:Bool) throws -> (Snapshot,Int64,URL?) {
        let stats = try scan(candidate,media:false)
        let fresh = try Snapshot.read(candidate,id:id)
        guard !requireEncryption || fresh.encrypted else { throw Failure("Le chiffrement demandé n’est pas confirmé.") }
        try Task.checkCancellation()
        if let previous {
            guard fresh.modified > previous.modified, try Snapshot.read(current,id:id).modified == previous.modified else {
                throw Failure("Version incohérente. La sauvegarde en place est conservée.")
            }
            guard renamex_np(current.path,candidate.path,UInt32(RENAME_SWAP)) == 0 else {
                throw Failure("Ce disque ne permet pas l’échange atomique. Copie précédente conservée.")
            }
            // Ne jamais supprimer l’ancienne version, même en cas d’échec de renommage.
            let folder = parent.appendingPathComponent("Version-"+String(Int(Date().timeIntervalSince1970))+"-"+id.suffix(6))
            do { try fm.moveItem(at:stage,to:folder); return (fresh,stats.bytes,folder) }
            catch { return (fresh,stats.bytes,stage) }
        }
        guard renamex_np(candidate.path,current.path,UInt32(RENAME_EXCL)) == 0 else { throw Failure("Dossier déjà présent ou disque inaccessible.") }
        _ = rmdir(stage.path)
        return (fresh,stats.bytes,nil)
    }
}
