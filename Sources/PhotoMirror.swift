import Foundation
import Photos
import Darwin

// Only exact paths seen during an export (or the explicit initial inventory)
// can enter this index. Never infer a deletion from a missing fetch result.
struct MirrorFile:Codable,Equatable {
    let key:String
    let device:Int32
    let inode:UInt64
    let bytes:Int64
    let seconds:Int
    let nanos:Int
    static func read(_ path:URL,key:String)->MirrorFile? {
        var st = stat()
        guard lstat(path.path,&st)==0, st.st_mode & S_IFMT == S_IFREG,
              st.st_nlink == 1, st.st_size > 0,
              (try? PhotoOutput(path:path,date:nil).exists()) == true else {return nil}
        return Self(key:key,device:st.st_dev,inode:st.st_ino,bytes:st.st_size,
                    seconds:st.st_mtimespec.tv_sec,nanos:st.st_mtimespec.tv_nsec)
    }
}

struct MirrorIndex:Codable {
    let id:UUID
    let root:String
    let media:Media
    let layout:Layout
    let token:Data
    var files:[String:MirrorFile] = [:]
    static let url = support.appendingPathComponent("SuiviPhotos.json")
    func matches(_ prefs:Preferences)->Bool {
        id == prefs.mirrorID && root == prefs.photoURL.standardizedFileURL.path &&
        media == prefs.media && layout == prefs.layout
    }
    static func load(_ prefs:Preferences,at url:URL = Self.url) throws ->Self {
        guard let values = try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]),
              values.isRegularFile == true,values.isSymbolicLink == false,
              let data = try? Data(contentsOf:url),
              let index = try? JSONDecoder().decode(Self.self,from:data),index.matches(prefs)
        else {throw Failure("Suivi des suppressions indisponible. Désactivez puis réactivez-le dans Réglages pour refaire l’inventaire.")}
        return index
    }
    func save(at url:URL = Self.url) throws {
        try Task.checkCancellation()
        do {try JSONEncoder().encode(self).write(to:url,options:.atomic)}
        catch {throw Failure("Impossible d’enregistrer le suivi des suppressions. Vérifiez le disque.")}
    }
    mutating func record(_ file:URL,key:String) {
        guard file.path.hasPrefix(root+"/"),let item = MirrorFile.read(file,key:key) else {return}
        let relative = String(file.path.dropFirst(root.count+1))
        if files[relative] == nil {files[relative] = item}
    }
    func safeURL(_ relative:String)->URL? {
        let parts = relative.components(separatedBy:"/")
        guard parts.count <= 4,parts.allSatisfy({!$0.isEmpty && !$0.hasPrefix(".")}) else {return nil}
        var dir = URL(fileURLWithPath:root,isDirectory:true)
        guard FinderBackup.directory(dir) else {return nil}
        for part in parts.dropLast() {
            dir.appendPathComponent(part,isDirectory:true)
            guard FinderBackup.directory(dir) else {return nil}
        }
        return dir.appendingPathComponent(parts.last!)
    }
}

struct PhotoMirror {
    struct Changes {
        let token:Data
        var deleted = Set<String>()
        var reset = false
    }
    var index:MirrorIndex
    let deleted:Set<String>
    var present = Set<String>()
    var reset = false
    var removed = 0, protected = 0
    var summary:String {
        var result = "\(removed) fichier(s) placé(s) dans la Corbeille."
        if protected > 0 {result += " \(protected) copie(s) modifiée(s) ou non vérifiable(s) conservée(s)."}
        if reset {result += " Historique Photos indisponible. Suivi réinitialisé sans retrait."}
        return result
    }
    static func changes(since data:Data?) throws ->Changes {
        guard PhotoAccess.status == .authorized else {throw Failure("Accès complet à Photos requis pour suivre les suppressions.")}
        let library = PHPhotoLibrary.shared()
        let current = try NSKeyedArchiver.archivedData(withRootObject:library.currentChangeToken,requiringSecureCoding:true)
        guard let data else {return Changes(token:current)}
        do {
            guard let token = try NSKeyedUnarchiver.unarchivedObject(ofClass:PHPersistentChangeToken.self,from:data)
            else {return Changes(token:current,reset:true)}
            var deleted = Set<String>()
            for change in try library.fetchPersistentChanges(since:token) {
                let detail = try change.changeDetails(for:.asset)
                deleted.formUnion(detail.deletedLocalIdentifiers)
                deleted.subtract(detail.insertedLocalIdentifiers)
            }
            // Also protect a restored, hidden or differently filtered asset.
            if !deleted.isEmpty {
                let options = PHFetchOptions()
                options.includeAllBurstAssets = true
                options.includeHiddenAssets = true
                let existing = PHAsset.fetchAssets(withLocalIdentifiers:Array(deleted),options:options)
                for i in 0..<existing.count {deleted.remove(existing.object(at:i).localIdentifier)}
            }
            return Changes(token:current,deleted:Set(deleted.map(PhotoOutput.key)))
        } catch {
            // An expired token is not evidence that any asset was deleted.
            return Changes(token:current,reset:true)
        }
    }
    static func prepare(prefs:Preferences,starting:UUID?,sample:Bool,session:PhotoSession) async throws ->Self? {
        guard let id = starting ?? prefs.mirrorID else {return nil}
        guard PhotoAccess.status == .authorized else {
            if starting != nil {throw Failure("Autorisez l’accès complet à Photos avant d’activer le suivi.")}
            return nil
        }
        let prior = starting == nil ? try MirrorIndex.load(prefs) : nil
        if sample,let prior {return Self(index:prior,deleted:[])}
        let result:Result<Changes,Error> = try await session.read {Result {try changes(since:prior?.token)}}
        let diff = try result.get()
        let index = MirrorIndex(id:id,root:prefs.photoURL.standardizedFileURL.path,media:prefs.media,
                                layout:prefs.layout,token:diff.token,files:prior?.files ?? [:])
        return Self(index:index,deleted:diff.deleted,reset:diff.reset)
    }
    mutating func record(_ url:URL,key:String) {
        present.insert(key)
        index.record(url,key:key)
    }
    mutating func apply(sample:Bool,starting:Bool,authorized:()->Bool,trash:(URL)throws->Void) throws {
        guard !sample,!starting,!reset,!deleted.isEmpty else {return}
        let keys = deleted.subtracting(present)
        let candidates = index.files.filter {keys.contains($0.value.key)}
        for (path,item) in candidates {
            try Task.checkCancellation()
            guard authorized() else {throw Failure("Accès complet à Photos interrompu. Suivi suspendu.")}
            guard let url = index.safeURL(path),MirrorFile.read(url,key:item.key) == item else {
                protected += 1
                index.files[path] = nil
                continue
            }
            do {try trash(url)}
            catch {throw Failure("Impossible de déplacer une copie dans la Corbeille. \(removed) fichier(s) déjà déplacé(s). Aucun effacement définitif.")}
            index.files[path] = nil
            removed += 1
        }
    }
}
