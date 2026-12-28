import Foundation
import SQLite3

@main struct FinderBackupTests {
    static func check(_ ok:Bool,_ message:String) {
        precondition(ok,message)
        print("OK",message)
    }
    static func reject(_ message:String,_ action:()throws->Void) {
        do {try action();fatalError(message)} catch {print("OK",message)}
    }
    static func main() async throws {
        let base = URL(fileURLWithPath:fm.currentDirectoryPath).appendingPathComponent(".build/Test Finder "+UUID().uuidString)
        let local = base.appendingPathComponent("Sauvegarde iPhone ")
        let root = base.appendingPathComponent("MobileSync/Backup")
        let publisher = FinderBackup(root:root)
        let id = "00000000-1111111122222222"
        let file = String(repeating:"a",count:40)
        let date = Date(timeIntervalSince1970:1700000000)
        let contents = Data(repeating:42,count:1_048_579)
        try privateFolder(local)
        defer {try? fm.removeItem(at:base)}
        func fixture(_ dir:URL,_ time:Date, encrypted:Bool = false) throws -> LocalVersion {
            try privateFolder(dir.appendingPathComponent("aa"))
            func plist(_ name:String,_ info:[String:Any]) throws {
                try PropertyListSerialization.data(fromPropertyList:info,format:.binary,options:0).write(to:dir.appendingPathComponent(name+".plist"))
            }
            try plist("Status",["SnapshotState":"finished","Date":time])
            try plist("Info",["Target Identifier":id])
            try plist("Manifest",["IsEncrypted":encrypted,"ManifestKey":Data([1]),"BackupKeyBag":Data([2])])
            let url = dir.appendingPathComponent("Manifest.db")
            if encrypted {
                try Data(repeating:42,count:1024).write(to:url)
            } else {
                var db:OpaquePointer?
                precondition(sqlite3_open(url.path,&db)==SQLITE_OK)
                defer {sqlite3_close(db)}
                precondition(sqlite3_exec(db,"CREATE TABLE Files(fileID TEXT,flags INTEGER); INSERT INTO Files VALUES('\(file)',1);",nil,nil,nil)==SQLITE_OK)
            }
            try contents.write(to:dir.appendingPathComponent("aa/"+file))
            return LocalVersion(source:dir,snapshot:try Snapshot.read(dir,id:id))
        }
        let v = try fixture(local.appendingPathComponent(id),date)
        let old = try fixture(local.appendingPathComponent("Version-1/"+id),date.addingTimeInterval(-3600),encrypted:true)
        let all = try LocalVersion.versions(in:local)
        check(all.count==2 && all[0].snapshot.modified==date,"liste des versions triée par date")
        check(v.archiveName==id+"-20231114-221320","nom daté stable")
        reject("vérification sans création du dossier"){try publisher.access()}
        try publisher.access(create:true)
        let original = root.appendingPathComponent(id)
        try privateFolder(original)
        try contents.write(to:original.appendingPathComponent("existant"))
        reject("comparaison avant publication"){_ = try publisher.publish(v,verifyOnly:true)}
        var passes = [String:Int64]()
        let target = try publisher.publish(v,onRead:{phase,_,bytes,total in
            if bytes == total {passes[phase] = bytes}
        })
        check(passes.count==2 && passes.values.allSatisfy{$0 > contents.count},"progression exacte des deux lectures SHA-256")
        check(try Data(contentsOf:target.appendingPathComponent("aa/"+file))==contents,"copie datée et SHA-256 par blocs")
        check(try Data(contentsOf:original.appendingPathComponent("existant"))==contents,"sauvegarde Finder existante préservée")
        check(try publisher.publish(v)==target,"nouvel essai sans doublon")
        check(try publisher.publish(v,verifyOnly:true)==target,"comparaison seule")
        let encrypted = try publisher.publish(old)
        check(target != encrypted && FinderBackup.directory(encrypted),"coexistence des versions et structure chiffrée simulée")
        let changed = target.appendingPathComponent("aa/"+file)
        try Data(repeating:41,count:contents.count).write(to:changed)
        reject("altération à taille identique"){_ = try publisher.publish(v,verifyOnly:true)}
        reject("conflit de contenu sans remplacement"){_ = try publisher.publish(v)}
        check(try Data(contentsOf:changed).first==41,"copie divergente préservée")
        let src = v.source.appendingPathComponent("aa/"+file)
        check(try Data(contentsOf:src)==contents,"original indépendant du clone")
        try fm.removeItem(at:src)
        reject("fichier manquant dans le manifeste"){try FinderBackup.validate(v)}
        try fm.createSymbolicLink(at:src,withDestinationURL:changed)
        reject("lien vers une donnée extérieure"){try FinderBackup.validate(v)}
        try fm.removeItem(at:src)
        try contents.write(to:src)
        let next = try fixture(local.appendingPathComponent("Version-2/"+id),date.addingTimeInterval(30))
        let race = root.appendingPathComponent(next.archiveName)
        reject("création concurrente juste avant publication"){
            _ = try publisher.publish(next,progress:{phase,_ in
                if phase.hasPrefix("Comparaison de la copie avec") {try! Data([9]).write(to:race)}
            })
        }
        check(try Data(contentsOf:race)==Data([9]),"conflit concurrent intact")
        try fm.removeItem(at:race)
        let cancel = Task.detached {
            try publisher.publish(next,progress:{phase,_ in
                if phase.hasPrefix("Comparaison de la copie avec") { withUnsafeCurrentTask{$0?.cancel()} }
            })
        }
        do {_ = try await cancel.value;fatalError("annulation ignorée")} catch is CancellationError {print("OK arrêt pendant la comparaison")}
        check(try !fm.contentsOfDirectory(atPath:root.path).contains(where:{$0.hasPrefix(".abm-") || $0 == next.archiveName}),"aucune copie partielle après interruption")
        let link = base.appendingPathComponent("alias")
        try fm.createSymbolicLink(at:link,withDestinationURL:root)
        reject("lien de destination Finder refusé"){try FinderBackup(root:link).access(create:true)}
        try Data([0,1]).write(to:v.source.appendingPathComponent("Manifest.db"))
        reject("base SQLite corrompue"){try FinderBackup.validate(v)}
        reject("version source remplacée"){try FinderBackup.validate(LocalVersion(source:old.source,snapshot:v.snapshot))}
        let manifest = old.source.appendingPathComponent("Manifest.plist")
        try PropertyListSerialization.data(fromPropertyList:["IsEncrypted":true],format:.binary,options:0).write(to:manifest)
        reject("enveloppe de chiffrement absente"){try FinderBackup.validate(old)}
        var p = Preferences()
        let before = try JSONEncoder().encode(p)
        check(try JSONDecoder().decode(Preferences.self,from:before).finderEnabled,"migration des réglages 1.0")
        p.publishForFinder = false
        check(try !JSONDecoder().decode(Preferences.self,from:JSONEncoder().encode(p)).finderEnabled,"désactivation persistante")
    }
}
