import Foundation

@main struct PhotoMirrorTests {
    static func check(_ ok:Bool,_ what:String) {precondition(ok,what);print("OK",what)}
    static func main() async throws {
        let home = URL(fileURLWithPath:fm.currentDirectoryPath).appendingPathComponent(".build/Mirror-"+UUID().uuidString)
        let copies = home.appendingPathComponent("copies"),bin = home.appendingPathComponent("corbeille")
        try privateFolder(copies)
        let root = copies.standardizedFileURL
        defer {try? fm.removeItem(at:home)}
        try privateFolder(bin)
        var prefs = Preferences()
        let id = UUID()
        prefs.photos = root.path
        prefs.mirrorID = id
        let first = MirrorIndex(id:id,root:root.path,media:prefs.media,layout:prefs.layout,token:Data([1]))
        let key = PhotoOutput.key("live")
        var state = PhotoMirror(index:first,deleted:[key])
        func make(_ name:String,_ source:String) throws ->URL {
            let path = root.appendingPathComponent(PhotoOutput.name(name,id:source,extra:"",ext:"jpg"))
            let input = home.appendingPathComponent("source")
            try Data([1,2,3]).write(to:input)
            _ = try PhotoOutput(path:path,date:nil).publish(input)
            state.index.record(path,key:PhotoOutput.key(source))
            return path
        }
        let photo = try make("test.heic","live")
        let movie = try make("test.mov","live")
        let other = try make("other.heic","other")
        let personal = root.appendingPathComponent("autre.jpg")
        try Data([4]).write(to:personal)
        state.index.record(personal,key:key)
        check(state.index.files.count == 3,"identification des seules copies marquées par l’application")
        let indexURL = home.appendingPathComponent("test.json")
        try state.index.save(at:indexURL)
        let loaded = try MirrorIndex.load(prefs,at:indexURL)
        check(loaded.files == state.index.files && loaded.token == first.token,"persistance de l’inventaire et du repère de la photothèque")
        var changed = prefs
        changed.photos += "2"
        check(!loaded.matches(changed),"changement de destination protégé")
        changed = prefs;changed.media = .videos
        check(!loaded.matches(changed),"changement de filtre protégé")
        changed = prefs;changed.layout = .flat
        check(!loaded.matches(changed),"changement de classement protégé")
        changed = prefs;changed.mirrorID = nil
        check(!loaded.matches(changed),"ancien index ignoré après désactivation")
        let link = root.appendingPathComponent("lien")
        try fm.createSymbolicLink(at:link,withDestinationURL:home)
        check(loaded.safeURL("../copie.jpg") == nil && loaded.safeURL("/tmp/a") == nil &&
              loaded.safeURL("lien/cop.jpg") == nil,"traversée et dossier symbolique refusés")
        let keep:(URL)throws->Void = {_ in fatalError("déplacement inattendu")}
        try state.apply(sample:true,starting:false,authorized:{true},trash:keep)
        check(state.removed == 0,"essai sur trois éléments sans suppression")
        try state.apply(sample:false,starting:true,authorized:{true},trash:keep)
        check(state.removed == 0,"premier inventaire sans suppression")
        var missing = PhotoMirror(index:loaded,deleted:[])
        try missing.apply(sample:false,starting:false,authorized:{true},trash:keep)
        check(missing.removed == 0,"absence seule, même totale, insuffisante")
        var reset = state;reset.reset = true
        try reset.apply(sample:false,starting:false,authorized:{true},trash:keep)
        check(reset.removed == 0,"historique expiré sans déplacement")
        var restored = state;restored.present.insert(key)
        try restored.apply(sample:false,starting:false,authorized:{true},trash:keep)
        check(restored.removed == 0,"restauration avant passage prise en compte")
        do {
            try state.apply(sample:false,starting:false,authorized:{false},trash:keep)
            fatalError()
        } catch {check(state.removed == 0,"perte d’autorisation avant déplacement")}
        do {
            try state.apply(sample:false,starting:false,authorized:{true},trash:{_ in throw Failure("indisponible")})
            fatalError()
        } catch {check(state.removed == 0 && state.index.files == loaded.files,"corbeille indisponible sans effacement de secours")}
        var modified = PhotoMirror(index:loaded,deleted:[PhotoOutput.key("other")])
        try fm.setAttributes([.modificationDate:Date(timeIntervalSince1970:18)],ofItemAtPath:other.path)
        try modified.apply(sample:false,starting:false,authorized:{true},trash:keep)
        check(modified.protected == 1,"copie modifiée à taille identique conservée")
        let stop = Task.detached {
            var cancelled = PhotoMirror(index:loaded,deleted:[key])
            withUnsafeCurrentTask {$0?.cancel()}
            try cancelled.apply(sample:false,starting:false,authorized:{true},trash:keep)
        }
        do {try await stop.value;fatalError()} catch is CancellationError {print("OK annulation avant déplacement")}
        try state.apply(sample:false,starting:false,authorized:{true}) {url in
            try fm.moveItem(at:url,to:bin.appendingPathComponent(url.lastPathComponent))
        }
        check(state.removed == 2 && !fm.fileExists(atPath:photo.path) && !fm.fileExists(atPath:movie.path),"les deux parties de la Live Photo retirées ensemble du dossier")
        check(try Data(contentsOf:bin.appendingPathComponent(photo.lastPathComponent)) == Data([1,2,3]) &&
              Data(contentsOf:bin.appendingPathComponent(movie.lastPathComponent)) == Data([1,2,3]),"copie récupérable dans la corbeille simulée")
        check(fm.fileExists(atPath:other.path) && fm.fileExists(atPath:personal.path),"fichiers sans rapport conservés")
        try state.apply(sample:false,starting:false,authorized:{true},trash:keep)
        check(state.index.files.count == 1,"même événement traité une seule fois")
    }
}
