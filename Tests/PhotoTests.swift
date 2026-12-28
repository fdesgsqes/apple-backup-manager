import Foundation
import Photos

@main struct PhotoTests {
    static func check(_ ok:Bool,_ what:String) {precondition(ok,what); print("OK",what)}
    static func refuses(_ what:String,_ work:()throws->Void) {
        do {try work();fatalError(what)} catch {print("OK",what)}
    }
    static func main() async throws {
        let root = URL(fileURLWithPath:fm.currentDirectoryPath).appendingPathComponent(".build/Photos-"+UUID().uuidString)
        try privateFolder(root)
        defer {try? fm.removeItem(at:root)}
        check(!PhotoAccess.allowed(.notDetermined) && !PhotoAccess.allowed(.denied) && !PhotoAccess.allowed(.restricted),"accès absent bloqué")
        check(PhotoAccess.allowed(.authorized) && PhotoAccess.allowed(.limited),"accès total ou limité reconnu")
        check(PhotoAccess.label(.limited).contains("limité"),"avertissement en accès limité")
        let opts = PhotoExport.options(media:.all,sample:true)
        check(opts.fetchLimit == 3 && !opts.includeHiddenAssets && opts.includeAllBurstAssets,"essai limité à trois éléments visibles")
        check(opts.sortDescriptors?.first?.key == "creationDate" && opts.sortDescriptors?.first?.ascending == false,"éléments les plus récents en premier")
        check(PhotoExport.options(media:.all,sample:false).fetchLimit == 0,"inventaire complet sans limite")
        for media in Media.allCases {
            let rule = PhotoExport.options(media:media,sample:false).predicate!
            check(rule.evaluate(with:["mediaType":PHAssetMediaType.image.rawValue]) == (media != .videos) &&
                  rule.evaluate(with:["mediaType":PHAssetMediaType.video.rawValue]) == (media != .photos) &&
                  !rule.evaluate(with:["mediaType":PHAssetMediaType.audio.rawValue]),"filtre \(media.rawValue)")
        }
        check(PhotoExport.original(.photo,video:false) && PhotoExport.original(.alternatePhoto,video:false),"photo et original alternatif")
        check(PhotoExport.original(.pairedVideo,video:false) && !PhotoExport.original(.pairedVideo,video:true),"partie vidéo de Live Photo")
        check(PhotoExport.original(.video,video:true) && !PhotoExport.original(.fullSizeVideo,video:true) && !PhotoExport.original(.adjustmentData,video:false),"original vidéo sans doublon édité")
        let date = Date(timeIntervalSince1970:1700000000)
        for (index,layout) in Layout.allCases.enumerated() {
            let dir = try PhotoOutput.folder(root,layout:layout,date:date)
            check(dir.pathComponents.count-root.pathComponents.count == [2,3,1,0][index],"classement \(layout.rawValue)")
        }
        check(try PhotoOutput.folder(root,layout:.days,date:nil).lastPathComponent == "Sans date","classement sans date stable")
        let name = PhotoOutput.name("IMG_01.HEIC",id:"first",extra:"",ext:"jpg")
        check(name == PhotoOutput.name("IMG_01.HEIC",id:"first",extra:"",ext:"jpg") && name.hasSuffix(".HEIC"),"nom stable et extension conservée")
        check(name != PhotoOutput.name("IMG_01.HEIC",id:"second",extra:"",ext:"jpg"),"homonymes différenciés")
        let hostile = PhotoOutput.name("../../"+String(repeating:"é",count:320)+".HEIC",id:"a",extra:"",ext:"jpg")
        check(!hostile.contains("/") && !hostile.hasPrefix(".") && hostile.utf8.count<255,"nom de fichier contenu dans la destination")
        let temp = root.appendingPathComponent(".part")
        let dest = PhotoOutput(path:root.appendingPathComponent(name),date:date)
        try Data().write(to:temp)
        refuses("refus de publier une copie vide"){_ = try dest.publish(temp)}
        try Data([1,2,3]).write(to:temp)
        check(try dest.publish(temp)==3,"publication atomique de l’original")
        check(try dest.exists(),"relance sans nouvelle copie")
        try Data([1,2,3]).write(to:temp)
        check(try dest.publish(temp)==0,"collision de données identiques sans doublon")
        try Data([3,3,3]).write(to:temp)
        refuses("refus de remplacer un original existant"){_ = try dest.publish(temp)}
        check(try Data(contentsOf:dest.path)==Data([1,2,3]),"copie précédente intacte")
        let file = try FileHandle(forWritingTo:dest.path)
        try file.truncate(atOffset:2);try file.close()
        refuses("détection d’un original tronqué"){_ = try dest.exists()}
        let alias = root.appendingPathComponent("alias")
        try fm.createSymbolicLink(at:alias,withDestinationURL:dest.path)
        refuses("lien vers un fichier refusé"){_ = try PhotoOutput(path:alias,date:nil).exists()}
        let unsafe = root.appendingPathComponent("unsafe")
        try privateFolder(unsafe)
        try fm.createSymbolicLink(at:unsafe.appendingPathComponent("Sans date"),withDestinationURL:root)
        refuses("dossier symbolique refusé"){_ = try PhotoOutput.folder(unsafe,layout:.days,date:nil)}
        var p = Preferences()
        p.photos = root.appendingPathComponent("Photos.photoslibrary/Originals").path
        try privateFolder(p.photoURL)
        refuses("export dans la photothèque interdit"){try PhotoExport.validateRoot(p)}
        p.photos = p.phone
        refuses("export dans les sauvegardes iPhone interdit"){try PhotoExport.validateRoot(p)}
        var archive = Archive()
        archive.prefs.minutes = 120
        archive.prefs.approvedCloud = true
        archive.prefs.nativePhotos = nil
        archive.prefs.layout = .days
        archive.history = [Entry(job:.backup,result:"Réussite")]
        let state = root.appendingPathComponent("Etat.json")
        try archive.save(to:state)
        let imported = try Archive.load(state)
        check(imported.prefs.nativePhotos == true && !imported.prefs.approvedCloud,"aucun transfert automatique au changement de source")
        check(imported.prefs.minutes==120 && imported.prefs.layout == .days && imported.history.first?.job == .backup,"réglages et historique iPhone conservés")
        archive.prefs.nativePhotos = true
        try archive.save(to:state)
        check(try Archive.load(state).prefs.approvedCloud,"autorisation de copie native conservée au redémarrage")
        let cancelled = Task.detached {
            withUnsafeCurrentTask{$0?.cancel()}
            _ = try PhotoOutput(path:root.appendingPathComponent("cancel.jpg"),date:nil).publish(temp)
        }
        do {try await cancelled.value;fatalError()} catch is CancellationError {print("OK annulation avant publication")}
    }
}
