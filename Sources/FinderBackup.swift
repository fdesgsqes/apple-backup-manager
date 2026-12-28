import Foundation
import Darwin
import CryptoKit
import SQLite3

let mobileSync = home.appendingPathComponent("Library/Application Support/MobileSync", isDirectory:true)
let finderRoot = mobileSync.appendingPathComponent("Backup", isDirectory:true)

struct LocalVersion: Identifiable {
    let source: URL
    let snapshot: Snapshot
    var device: String { source.lastPathComponent }
    var id: String { source.path }
    var label: String { dateText(snapshot.modified)+"  ·  …"+device.suffix(6)+(snapshot.encrypted ? "  ·  Chiffrée":"  ·  Non chiffrée") }
    var archiveName: String {
        let f = DateFormatter()
        f.locale = Locale(identifier:"en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT:0)
        f.dateFormat = "yyyyMMdd-HHmmss"
        return device+"-"+f.string(from:snapshot.modified)
    }
    static func versions(in root:URL) throws -> [LocalVersion] {
        guard !overlaps(root,mobileSync),FinderBackup.directory(root) else {throw Failure("Destination locale inaccessible ou réservée au Finder.")}
        var results = [LocalVersion]()
        func inspect(_ url:URL) {
            let id = url.lastPathComponent
            guard validID(id), FinderBackup.directory(url), let snap = try? Snapshot.read(url,id:id) else {return}
            results.append(LocalVersion(source:url,snapshot:snap))
        }
        for u in try fm.contentsOfDirectory(at:root,includingPropertiesForKeys:nil,options:.skipsHiddenFiles) {
            if u.lastPathComponent.hasPrefix("Version-"), FinderBackup.directory(u) {
                for child in try fm.contentsOfDirectory(at:u,includingPropertiesForKeys:nil,options:.skipsHiddenFiles) { inspect(child) }
            } else { inspect(u) }
        }
        return results.sorted{$0.snapshot.modified > $1.snapshot.modified}
    }
}

struct FinderBackup {
    let root:URL
    init(root:URL = finderRoot) { self.root = root }
    static func directory(_ url:URL)->Bool {
        var st = stat()
        return lstat(url.path,&st) == 0 && st.st_mode & S_IFMT == S_IFDIR
    }
    static let denied = Failure("Accès à MobileSync indisponible. Autorisez le dossier Backup dans Restauration ou vérifiez les droits macOS, puis réessayez.")
    static let conflict = Failure("Une archive du même nom est différente ou inaccessible. Aucun fichier existant n’a été remplacé.")
    static let invalid = Failure("Manifeste incomplet, incohérent ou illisible. La copie pour le Finder est suspendue.")
    func access(create:Bool = false) throws {
        for url in [root.deletingLastPathComponent(),root] {
            var st = stat()
            if lstat(url.path,&st) != 0, errno == ENOENT, create {
                guard mkdir(url.path,0o700) == 0 || errno == EEXIST else { throw Self.denied }
            }
            guard Self.directory(url) else {throw Self.denied}
        }
        guard fm.isWritableFile(atPath:root.path),let handle = opendir(root.path) else { throw Self.denied }
        closedir(handle)
    }

    // Only read the immutable, finished manifest. Encrypted manifests are opaque.
    static func validate(_ version:LocalVersion) throws {
        let dir = version.source
        guard validID(version.device), directory(dir), directory(dir.deletingLastPathComponent()),
              let current = try? Snapshot.read(dir,id:version.device),
              current.modified == version.snapshot.modified, current.encrypted == version.snapshot.encrypted
        else { throw Failure("Cette version a changé ou n’est plus disponible. Actualisez la liste.") }
        let db = dir.appendingPathComponent("Manifest.db")
        if current.encrypted {
            let plist = try Data(contentsOf:dir.appendingPathComponent("Manifest.plist"))
            guard let meta = try PropertyListSerialization.propertyList(from:plist,format:nil) as? [String:Any],
                  let bag = meta["BackupKeyBag"] as? Data, !bag.isEmpty,
                  let key = meta["ManifestKey"] as? Data, !key.isEmpty,
                  let bytes = try db.resourceValues(forKeys:[.fileSizeKey]).fileSize,
                  bytes >= 512, bytes % 16 == 0 else {throw invalid}
            return
        }
        var conn:OpaquePointer?
        defer {sqlite3_close(conn)}
        guard sqlite3_open_v2(db.absoluteString+"?immutable=1",&conn,SQLITE_OPEN_READONLY | SQLITE_OPEN_URI,nil) == SQLITE_OK else {throw invalid}
        func prepare(_ sql:String) throws -> OpaquePointer {
            var stmt:OpaquePointer?
            guard sqlite3_prepare_v2(conn,sql,-1,&stmt,nil) == SQLITE_OK, let stmt else {throw invalid}
            return stmt
        }
        let integrity = try prepare("PRAGMA integrity_check(1)")
        defer {sqlite3_finalize(integrity)}
        guard sqlite3_step(integrity) == SQLITE_ROW,let verdict = sqlite3_column_text(integrity,0),
              String(cString:verdict) == "ok" else {throw invalid}
        let files = try prepare("SELECT fileID FROM Files WHERE flags=1")
        defer {sqlite3_finalize(files)}
        var count = 0
        while true {
            try Task.checkCancellation()
            let step = sqlite3_step(files)
            if step == SQLITE_DONE {break}
            guard step == SQLITE_ROW,let raw = sqlite3_column_text(files,0),sqlite3_column_bytes(files,0)==40 else {throw invalid}
            let name = String(cString:raw)
            guard name.utf8.count==40,name.allSatisfy({$0.isHexDigit}) else {throw invalid}
            let folder = dir.appendingPathComponent(String(name.prefix(2)))
            var st = stat()
            guard directory(folder),lstat(folder.appendingPathComponent(name).path,&st)==0, st.st_mode & S_IFMT == S_IFREG
            else {throw Failure("Fichier référencé par le manifeste absent ou inaccessible.")}
            count += 1
        }
        guard count > 0 else {throw invalid}
    }

    // Hash relative paths and file contents in stable order with bounded memory.
    static func digest(_ url:URL, progress:(Int,Int64)->Void) throws -> Data {
        var bytes:Int64 = 0, last = ProcessInfo.processInfo.systemUptime
        var hash = SHA256(), count = 0
        // Reuse a single buffer even when a detached task processes a very large backup.
        let block = UnsafeMutableRawBufferPointer.allocate(byteCount:1_048_576,alignment:64)
        defer {block.deallocate()}
        func hashFile(_ item:URL, _ expected:stat) throws {
            let fd = open(item.path,O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else {throw invalid}
            defer {close(fd)}
            var info = stat()
            guard fstat(fd,&info)==0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_ino==expected.st_ino,info.st_dev==expected.st_dev else {throw invalid}
            var h = SHA256(), length:Int64 = 0
            while true {
                try Task.checkCancellation()
                let n = Darwin.read(fd,block.baseAddress,block.count)
                if n == 0 {break}
                if n < 0 && errno == EINTR {continue}
                guard n > 0 else {throw invalid}
                length += Int64(n)
                h.update(bufferPointer:UnsafeRawBufferPointer(start:block.baseAddress,count:n))
                bytes += Int64(n)
                let now = ProcessInfo.processInfo.systemUptime
                if now-last >= 0.25 {progress(count,bytes); last = now}
            }
            guard length == expected.st_size else {throw invalid}
            hash.update(data:Data(h.finalize()))
            count += 1
        }
        func visit(_ folder:URL) throws {
            try Task.checkCancellation()
            for name in try fm.contentsOfDirectory(atPath:folder.path).sorted() {
                try autoreleasepool {
                    try Task.checkCancellation()
                    let item = folder.appendingPathComponent(name)
                    var st = stat()
                    guard lstat(item.path,&st)==0 else {throw invalid}
                    hash.update(data:Data((name+"\0").utf8))
                    switch st.st_mode & S_IFMT {
                    case S_IFDIR:
                        hash.update(data:Data([1]))
                        try visit(item)
                        hash.update(data:Data([0]))
                    case S_IFREG:
                        hash.update(data:Data([2]))
                        try hashFile(item,st)
                    default: throw Failure("Lien ou fichier spécial refusé dans la sauvegarde.")
                    }
                }
            }
        }
        guard directory(url) else {throw invalid}
        try visit(url)
        progress(count,bytes)
        return Data(hash.finalize())
    }

    func publish(_ version:LocalVersion, verifyOnly:Bool = false,
                 onRead:(String,Int,Int64,Int64)->Void = {_,_,_,_ in},
                 progress:(String,Int?)->Void = {_,_ in}) throws -> URL {
        try Task.checkCancellation()
        let source = version.source
        guard !overlaps(source,root) else {throw Failure("Séparez les archives locales du dossier du Finder.")}
        try access(create:!verifyOnly)
        progress("Contrôle du manifeste iOS",nil)
        try Self.validate(version)
        let target = root.appendingPathComponent(version.archiveName,isDirectory:true)
        var st = stat()
        let exists = lstat(target.path,&st)==0
        guard exists || errno == ENOENT else {throw Self.denied}
        if exists && !Self.directory(target) {throw Self.conflict}
        if verifyOnly && !exists {throw Failure("Aucune copie datée correspondante dans MobileSync. Choisissez « Préparer pour le Finder ».")}
        progress("Calcul des empreintes SHA-256 de l’original",nil)
        let total = TransferSample.read(source)?.bytes ?? 0
        let reference = try Self.digest(source) { onRead("Empreintes de l’original",$0,$1,total) }
        try Task.checkCancellation()
        let pending = root.appendingPathComponent(".abm-"+UUID().uuidString)
        let clone = pending.appendingPathComponent("Copie")
        var staged = false
        defer {if staged {try? fm.removeItem(at:pending)}}
        if !exists {
            progress("Préparation de la copie privée",nil)
            _ = try checkDestination(root)
            guard mkdir(pending.path,0o700) == 0 else {throw Self.denied}
            staged = true
            if clonefile(source.path,clone.path,0) != 0 {
                guard [EXDEV,ENOTSUP,EINVAL].contains(errno), !fm.fileExists(atPath:clone.path) else {
                    throw Failure("Clonage impossible. Vérifiez le disque et les droits sur MobileSync.")
                }
                let stats = try scan(source,media:false)
                _ = try checkDestination(root,minimum:reserve+stats.bytes)
                try fm.copyItem(at:source,to:clone)
            }
        }
        let final = exists ? target : clone
        progress("Comparaison de la copie avec l’original",nil)
        let copy = try Self.digest(final) { onRead("Comparaison de la copie",$0,$1,total) }
        guard copy == reference else {throw exists ? Self.conflict : Failure("Les empreintes diffèrent. Copie non publiée.")}
        let check = try Snapshot.read(final,id:version.device)
        guard check.modified == version.snapshot.modified,check.encrypted == version.snapshot.encrypted else {throw Self.invalid}
        try Task.checkCancellation()
        if !exists {
            guard renamex_np(clone.path,target.path,UInt32(RENAME_EXCL)) == 0 else {
                if errno == EEXIST {throw Self.conflict}
                throw Failure("Publication impossible. Vérifiez les droits et l’espace disponible dans MobileSync.")
            }
        }
        return target
    }
}
