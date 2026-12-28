import Foundation
import CryptoKit
import Darwin
import Photos
import UniformTypeIdentifiers

enum PhotoAccess {
    static func allowed(_ status:PHAuthorizationStatus)->Bool {
        status == .authorized || status == .limited
    }
    static func label(_ status:PHAuthorizationStatus)->String {
        switch status {
        case .authorized: return "Accès autorisé"
        case .limited: return "Accès limité aux éléments autorisés"
        case .denied: return "Accès refusé dans macOS"
        case .restricted: return "Accès restreint par macOS"
        default: return "Autorisation nécessaire"
        }
    }
    static var status:PHAuthorizationStatus {PHPhotoLibrary.authorizationStatus(for:.readWrite)}
}

struct PhotoOutput {
    let path:URL
    let date:Date?
    static let marker = "fr.local.AppleBackupManager.originalSize"
    static let collision = Failure("Un fichier existant est différent ou incomplet. Il a été conservé. Vérifiez le dossier de destination.")
    static let unsafe = Failure("Destination photo inaccessible ou lien symbolique refusé.")
    static func folder(_ root:URL, layout:Layout, date:Date?,using cached:DateFormatter? = nil,create:Bool = true) throws ->URL {
        if layout == .flat {return root}
        var components = ["Sans date"]
        if let date {
            let formatter = cached ?? makeFormatter(layout)
            components = formatter.string(from:date).components(separatedBy:"/")
        }
        var dir = root
        for part in components {
            dir.appendPathComponent(part,isDirectory:true)
            guard !create || mkdir(dir.path,0o700) == 0 || errno == EEXIST,
                  FinderBackup.directory(dir) else {throw unsafe}
        }
        return dir
    }
    static func makeFormatter(_ layout:Layout)->DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"fr_FR")
        formatter.calendar = Calendar(identifier:.gregorian)
        formatter.dateFormat = layout.format
        return formatter
    }
    static func key(_ id:String)->String {
        SHA256.hash(data:Data(id.utf8)).prefix(10).map{String(format:"%02x",$0)}.joined()
    }
    static func name(_ original:String,id:String,extra:String,ext:String)->String {
        let cleaned = original.components(separatedBy:CharacterSet(charactersIn:"/:\\").union(.controlCharacters)).joined(separator:"_")
        let stem = (cleaned as NSString).deletingPathExtension.trimmingCharacters(in:CharacterSet(charactersIn:". ").union(.whitespacesAndNewlines))
        var base = ""
        for character in stem {
            if base.utf8.count + character.utf8.count > 145 {break}
            base.append(character)
        }
        let suffix = key(id)
        let originalExt = (cleaned as NSString).pathExtension
        let format = !originalExt.isEmpty && originalExt.count <= 12 && originalExt.allSatisfy({$0.isASCII && ($0.isLetter || $0.isNumber)}) ? originalExt : ext
        return (base.isEmpty ? "Original" : base)+"-"+suffix+extra+"."+format
    }
    func exists() throws ->Bool {
        var st = stat()
        guard lstat(path.path,&st)==0 else {
            if errno == ENOENT {return false}
            throw Self.unsafe
        }
        guard st.st_mode & S_IFMT == S_IFREG,st.st_size > 0 else {throw Self.collision}
        var originalSize:Int64 = 0
        let n = getxattr(path.path,Self.marker,&originalSize,8,0,XATTR_NOFOLLOW)
        if n == 8 {
            guard originalSize == st.st_size else {throw Self.collision}
            return true
        }
        // On volumes without extended attributes compare the complete files before skipping.
        return false
    }
    func publish(_ file:URL) throws ->Int64 {
        try Task.checkCancellation()
        var st = stat()
        guard lstat(file.path,&st)==0, st.st_mode & S_IFMT == S_IFREG, st.st_size>0 else {throw Failure("Original vide ou incomplet. La copie sera réessayée.")}
        var bytes = st.st_size
        _ = setxattr(file.path,Self.marker,&bytes,8,0,XATTR_NOFOLLOW)
        if let date {try? fm.setAttributes([.creationDate:date,.modificationDate:date],ofItemAtPath:file.path)}
        if renamex_np(file.path,path.path,UInt32(RENAME_EXCL))==0 {return bytes}
        guard errno == EEXIST else {throw Self.unsafe}
        var other = stat()
        guard lstat(path.path,&other)==0,other.st_mode & S_IFMT == S_IFREG,other.st_size == bytes,
              fm.contentsEqual(atPath:file.path,andPath:path.path) else {throw Self.collision}
        return 0
    }
}

// These counters are accessed only inside PhotoRequest.receive.
final class PhotoStream: @unchecked Sendable {
    private var received:Int64 = 0
    private var nextCheck:Int64 = 0
    private var lastUpdate:TimeInterval = 0
    typealias Start = @Sendable (PhotoRequest<Void>, @escaping @Sendable (Data) -> Void) -> Void
    static func source(_ resource:PHAssetResource) -> Start {
        { request, data in
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = true
            options.progressHandler = { request.progress($0) }
            let manager = PHAssetResourceManager.default()
            let id = manager.requestData(for:resource,options:options,dataReceivedHandler:data) { error in
                if error != nil {
                    request.complete(.failure(Failure("Photos n’a pas pu fournir l’original. Vérifiez l’accès à Photos et la connexion iCloud, puis relancez la copie.")))
                } else {request.complete(.success(()))}
            }
            request.registerCancel { manager.cancelDataRequest(id) }
        }
    }
    func download(_ source:@escaping Start, request:PhotoRequest<Void>, to destination:PhotoOutput, progress:@escaping @Sendable(Int64)->Void) async throws ->Int64 {
        try Task.checkCancellation()
        let dir = destination.path.deletingLastPathComponent()
        let temp = dir.appendingPathComponent(".abm-photo-"+UUID().uuidString+".part")
        let fd = open(temp.path,O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,0o600)
        guard fd >= 0 else {throw PhotoOutput.unsafe}
        let stream = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer {try? stream.close(); _ = unlink(temp.path)}
        try await request.wait { [self] in
            source(request) { [self] data in
                guard !data.isEmpty else {return}
                request.receive {
                    if received >= nextCheck {
                        guard let free = freeBytes(dir),free > reserve + Int64(data.count) else {throw Failure("Espace disque insuffisant pour les originaux. Les fichiers terminés sont conservés.")}
                        nextCheck = received + 16_777_216
                    }
                    try stream.write(contentsOf:data)
                    received += Int64(data.count)
                    let now = ProcessInfo.processInfo.systemUptime
                    if now-lastUpdate > 0.25 {lastUpdate = now; progress(received)}
                }
            }
        }
        try Task.checkCancellation()
        try stream.synchronize()
        try stream.close()
        return try destination.publish(temp)
    }
}

struct PhotoExport {
    let prefs:Preferences
    let session:PhotoSession
    let sample:Bool
    var startingMirror:UUID? = nil
    let update:@Sendable(Meter)->Void
    static func options(media:Media,sample:Bool)->PHFetchOptions {
        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
        options.includeHiddenAssets = false
        let image = PHAssetMediaType.image.rawValue, movie = PHAssetMediaType.video.rawValue
        options.predicate = media == .all ? NSPredicate(format:"mediaType == %d OR mediaType == %d",image,movie)
            : NSPredicate(format:"mediaType == %d",media == .photos ? image : movie)
        options.sortDescriptors = [NSSortDescriptor(key:"creationDate",ascending:false)]
        options.fetchLimit = sample ? 3 : 0
        return options
    }
    static func original(_ type:PHAssetResourceType, video:Bool)->Bool {
        video ? type == .video : [.photo,.alternatePhoto,.pairedVideo].contains(type)
    }
    static func validateRoot(_ prefs:Preferences) throws {
        let root = prefs.photoURL
        guard ![mobileSync,support,prefs.usbURL,Bundle.main.bundleURL].contains(where:{overlaps(root,$0)}),
              !root.resolvingSymlinksInPath().pathComponents.contains(where:{$0.lowercased().hasSuffix(".photoslibrary")}),
              root.path != home.path else {throw Failure("Choisissez un dossier indépendant de la photothèque et des sauvegardes iPhone.")}
        _ = try checkDestination(root)
    }
    func run() async throws -> (Meter,Totals,String) {
        guard PhotoAccess.allowed(PhotoAccess.status) else {throw Failure("Autorisez l’accès à Photos dans macOS.")}
        try Self.validateRoot(prefs)
        var meter = Meter(phase:"Inventaire de la photothèque",files:0)
        update(meter)
        let indexing = startingMirror != nil
        var mirror = try await PhotoMirror.prepare(prefs:prefs,starting:startingMirror,sample:sample,session:session)
        let assets = try await session.read { PHAsset.fetchAssets(with:Self.options(media:prefs.media,sample:sample)) }
        let count = min(assets.count,sample ? 3 : assets.count)
        guard count > 0 else {throw Failure("Aucun élément accessible avec ce filtre. Vérifiez la photothèque système, l’accès à Photos et le filtre choisi.")}
        let formatter = PhotoOutput.makeFormatter(prefs.layout)
        var last:TimeInterval = 0
        for index in 0..<count {
            let (asset,originals) = try await session.read {
                let item = assets.object(at:index)
                return (item,PHAssetResource.assetResources(for:item).filter{Self.original($0.type,video:item.mediaType == .video)})
            }
            try Task.checkCancellation()
            let video = asset.mediaType == .video
            guard originals.contains(where:{$0.type == (video ? .video : .photo) || (!video && $0.type == .alternatePhoto)}),
                  !asset.mediaSubtypes.contains(.photoLive) || originals.contains(where:{$0.type == .pairedVideo})
            else {throw Failure("Original ou partie de Live Photo indisponible. Attendez la synchronisation de Photos puis réessayez.")}
            meter.phase = "Élément \(index+1) sur \(count)"
            meter.percent = Double(index)*100/Double(count)
            let folder:URL
            do {folder = try PhotoOutput.folder(prefs.photoURL,layout:prefs.layout,date:asset.creationDate,using:formatter,create:!indexing)}
            catch {if indexing {continue};throw error}
            let key = PhotoOutput.key(asset.localIdentifier)
            mirror?.present.insert(key)
            var seen = Set<String>()
            for resource in originals {
                try Task.checkCancellation()
                let ext = UTType(resource.uniformTypeIdentifier)?.preferredFilenameExtension ?? (video || resource.type == .pairedVideo ? "mov":"heic")
                let base:String
                if #available(macOS 27,*) {base = resource.filename ?? "Original"}
                else {base = resource.originalFilename}
                let extra = resource.type == .alternatePhoto ? "-alt":""
                var name = PhotoOutput.name(base,id:asset.localIdentifier,extra:extra,ext:ext)
                if !seen.insert(name.lowercased()).inserted {
                    name = PhotoOutput.name(base,id:asset.localIdentifier,extra:"-\(resource.type.rawValue)-\(seen.count)",ext:ext)
                    guard seen.insert(name.lowercased()).inserted else {throw PhotoOutput.collision}
                }
                let destination = PhotoOutput(path:folder.appendingPathComponent(name),date:asset.creationDate)
                meter.file = base
                let now = ProcessInfo.processInfo.systemUptime
                if now-last > 0.25 {last = now;update(meter)}
                if indexing {mirror?.record(destination.path,key:key);continue}
                if try destination.exists() {mirror?.record(destination.path,key:key);continue}
                let current = meter
                let bytes = try await session.perform { (request:PhotoRequest<Void>) in
                    update(current)
                    return try await PhotoStream().download(PhotoStream.source(resource),request:request,to:destination) {n in
                        var m = current; m.bytes += n; update(m)
                    }
                }
                mirror?.record(destination.path,key:key)
                if bytes > 0 {meter.files = (meter.files ?? 0)+1;meter.bytes += bytes}
            }
        }
        try Task.checkCancellation()
        guard PhotoAccess.allowed(PhotoAccess.status) else {throw Failure("Accès à Photos interrompu.")}
        meter.phase = "\(count) éléments examinés • Vérification du dossier"
        meter.percent = 100;meter.file = "";update(meter)
        var totals = try scan(prefs.photoURL,media:true)
        try await session.ready()
        var report = ""
        if var tracking = mirror {
            guard PhotoAccess.status == .authorized else {throw Failure("Suivi suspendu. Accès complet à Photos requis.")}
            meter.phase = "Vérification des suppressions";update(meter)
            try tracking.apply(sample:sample,starting:indexing,authorized:{PhotoAccess.status == .authorized}) { url in
                try fm.trashItem(at:url,resultingItemURL:nil)
            }
            if tracking.removed > 0 {totals = try scan(prefs.photoURL,media:true)}
            try tracking.index.save()
            if indexing {report = "Suivi actif pour \(tracking.index.files.count) fichier(s). Aucun fichier déplacé."}
            else if !sample {report = tracking.summary}
        } else if prefs.mirrorID != nil && !sample {report = "Suivi suspendu. Accès complet à Photos requis."}
        return (meter,totals,report)
    }
}
