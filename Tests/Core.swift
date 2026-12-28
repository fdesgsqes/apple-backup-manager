import Foundation
@main struct Tests {
 static var n = 0
 static func check(_ ok:Bool,_ msg:String) {
    precondition(ok,msg); n += 1;print("OK",msg)
 }
 static func refuses(_ msg:String, _ task:() throws -> Void) {
    do {try task();fatalError(msg)} catch {check(true,msg)}
 }
 static func main() throws {
    let path = URL(fileURLWithPath:fm.currentDirectoryPath).appendingPathComponent(".build/T-"+UUID().uuidString)
    try privateFolder(path)
    defer {try? fm.removeItem(at:path)}
    let sample = "00000000-1111111122222222"
    func data(_ u:URL,date:Date,state:String = "finished",encrypted:Bool = true) throws {
        try privateFolder(u)
        func write(_ f:String,_ d:[String:Any]) throws {
            try PropertyListSerialization.data(fromPropertyList:d,format:.binary,options:0).write(to:u.appendingPathComponent(f+".plist"))
        }
        try write("Status",["SnapshotState":state,"Date":date])
        try write("Info",["Target Identifier":sample])
        try write("Manifest",["IsEncrypted":encrypted])
        try Data(repeating:1,count:1024).write(to:u.appendingPathComponent("Manifest.db"))
    }
    let p = Preferences()
    check(!p.autoUSB && !p.approvedCloud && p.minutes==5,"valeurs sûres par défaut")
    check(p.phone.hasSuffix("/iPhone Backups"),"dossier iPhone par défaut")
    check(!overlaps(p.photoURL,p.usbURL),"destinations indépendantes")
    refuses("répertoire absent") {_ = try checkDestination(path.appendingPathComponent("absent"))}
    refuses("seuil d’espace insuffisant") {_ = try checkDestination(path,minimum:Int64.max)}
    refuses("identifiant invalide") {_ = try Transaction(path,"../sortie",force:false)}
    let first = try Transaction(path,sample,force:false)
    check(first.full,"première sauvegarde complète")
    let date = Date(timeIntervalSince1970:1700000000)
    try data(first.candidate,date:date)
    let result = try first.commit(requireEncryption:true)
    check(result.0.encrypted && result.1 > 0,"contrôle du manifeste et de la taille")
    let next = try Transaction(path,sample,force:false)
    check(!next.full,"clone incrémental APFS")
    refuses("rejet d’un clone inchangé") {_ = try next.commit(requireEncryption:true)}
    try data(next.candidate,date:date.addingTimeInterval(10),state:"interrupted")
    refuses("rejet d’une sauvegarde interrompue") {_ = try next.commit(requireEncryption:true)}
    let intact = try Snapshot.read(next.current,id:sample)
    check(intact.modified==date,"original intact après interruption")
    try data(next.candidate,date:date.addingTimeInterval(20),encrypted:false)
    refuses("refus du déclassement du chiffrement") {_ = try next.commit(requireEncryption:true)}
    try data(next.candidate,date:date.addingTimeInterval(30))
    let swapped = try next.commit(requireEncryption:true)
    let old = try Snapshot.read(swapped.2!.appendingPathComponent(sample),id:sample)
    check(old.modified == date,"ancienne version conservée après échange atomique")
    let collision = try Transaction(path,"11111111-2222222222222222",force:false)
    try data(collision.candidate,date:date)
    refuses("manifeste d’un autre appareil") {_ = try collision.commit(requireEncryption:false)}
    var meter = Meter()
    meter.parse("[======   ]  71% (2 MB/3 MB)")
    check(meter.percent==nil && meter.isBatch && meter.batchPercent==71 && meter.batchVolume=="2 MB / 3 MB","progression de lot distincte du total")
    meter.parse("[=======] 100% (3 MB/3 MB)    ")
    check(!meter.success && meter.percent==nil && meter.displayedPercent==100,"fin de lot sans faux succès")
    meter.parse("Receiving files")
    check(meter.displayedPercent==nil,"réinitialisation au lot suivant")
    meter.parse("[==    ]  12% (36.2 MB/306.1 MB)")
    check(meter.isBatch && meter.displayedPercent==12,"nouveau lot visible")
    meter.parse("[====] nan%")
    meter.parse("[====] 110%")
    check(meter.percent==nil,"rejet des pourcentages invalides")
    check(elapsedText(79)=="1 min 19 s" && elapsedText(3670)=="1 h 01 min 10 s","temps lisible")
    let candidate = path.appendingPathComponent("simulation")
    let incoming = candidate.appendingPathComponent("Snapshot")
    try privateFolder(incoming.appendingPathComponent("ac"))
    try Data(repeating:1,count:300).write(to:candidate.appendingPathComponent("précédent"))
    try Data(repeating:1,count:730).write(to:incoming.appendingPathComponent("ac/partiel"))
    try Data().write(to:incoming.appendingPathComponent("ac/vide"))
    let volume = TransferSample.read(incoming)!
    check(volume.bytes==730 && volume.files==2,"volume du transfert seul hors clone")
    let received = TransferSample(bytes:1730,files:2,time:volume.time+4)
    check(received.relative(to:volume).rate==250,"débit entre deux mesures")
    check(TransferSample(bytes:23,files:1,time:volume.time+8).relative(to:received).rate==nil,"aucun débit négatif en finalisation")
    let alias = incoming.appendingPathComponent("alias")
    try fm.createSymbolicLink(at:alias,withDestinationURL:candidate)
    check(TransferSample.read(incoming)==nil && TransferSample.read(alias)==nil,"aucun suivi de lien pendant le comptage")
    try fm.removeItem(at:alias)
    let signal = DispatchSemaphore(value:0)
    let watcher = TransferSample.monitor(candidate){ value in if value.bytes==730 && value.files==2 {signal.signal()} }
    check(signal.wait(timeout:.now()+3) == .success,"mise à jour indépendante de la sortie du moteur")
    watcher.cancel()
    meter.parse("[=====     ]  50%")
    check(meter.percent==50 && !meter.isBatch,"pourcentage global")
    meter.parse("[=== ] 78% (1 MB/2 MB)")
    check(meter.displayedPercent==50 && !meter.isBatch,"priorité à la progression globale")
    meter.parse("Received 82 files from device.")
    check(meter.files==82 && !meter.success,"décompte sans faux succès")
    meter.parse("Backup Successful.")
    check(meter.success && meter.displayedPercent == nil,"marqueur final et arrêt de la barre")
    let files = path.appendingPathComponent("photos")
    try privateFolder(files)
    for name in ["x.HEIC","x_HEVC.MOV","second.DNG","doc.txt","f.jpg.part"] {try Data([1]).write(to:files.appendingPathComponent(name))}
    let stats = try scan(files,media:true)
    check(stats.photos == 2 && stats.videos == 1 && stats.bytes==3,"comptage et exclusion des fichiers partiels")
    var archive = Archive()
    archive.history = [Entry(job:.auth)]
    archive.prefs.minutes = 10
    let history = path.appendingPathComponent("test.json")
    try archive.save(to:history)
    let decoded = try Archive.load(history)
    check(decoded.history.first?.result == "Interrompue" && decoded.prefs.minutes==10,"persistance et reprise après arrêt")
    let r2 = Runner()
    refuses("un code de retour nul seul ne valide pas iOS") {_ = try r2.execute(URL(fileURLWithPath:"/usr/bin/true"),[],update:{_ in})}
    let r3 = Runner()
    DispatchQueue.global().asyncAfter(deadline:.now()+0.3){r3.stop()}
    refuses("arrêt du processus") {_ = try r3.execute(URL(fileURLWithPath:"/bin/sleep"),["5"],update:{_ in})}
    print(n,"tests réussis")
 }
}
