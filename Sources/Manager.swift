import SwiftUI
import Photos
import Network
import ServiceManagement
import UserNotifications
import Darwin

struct Usage {
    let time = Date()
    var cpu:Double = 0, ram:Int64 = 0
    init() {
        var info = mach_task_basic_info()
        var n = mach_msg_type_number_t(MemoryLayout.size(ofValue:info)/4)
        let r = withUnsafeMutablePointer(to:&info) { p in
            p.withMemoryRebound(to:integer_t.self,capacity:Int(n)) { task_info(mach_task_self_,task_flavor_t(MACH_TASK_BASIC_INFO),$0,&n) }
        }
        if r == KERN_SUCCESS { ram = Int64(info.resident_size) }
        cpu = Double(clock())/Double(CLOCKS_PER_SEC)
    }
}
enum Tab:String,CaseIterable {
    case overview = "Vue d’ensemble", cloud = "Photos", phone = "Sauvegarde iPhone", restore = "Restauration", history = "Historique", settings = "Réglages"
    var icon:String {
        switch self {
        case .overview:return "square.grid.2x2"
        case .cloud:return "photo.on.rectangle.angled"
        case .phone:return "iphone"
        case .restore:return "arrow.counterclockwise.circle"
        case .history:return "clock.arrow.circlepath"
        case .settings:return "gearshape"
        }
    }
}
@MainActor final class Manager:ObservableObject {
    static let shared = Manager()
    let file = support.appendingPathComponent("Etat.json")
    @Published var store = Archive() { didSet { persist() } }
    var prefs:Preferences { get { store.prefs } set { store.prefs = newValue } }
    @Published var tab = Tab.overview
    @Published var phones:[Phone] = []
    @Published var selected = ""
    @Published var error = ""
    @Published var note = ""
    @Published var statusUSB = "Recherche en cours…"
    @Published var photoStatus = PhotoAccess.status
    var photoAllowed:Bool {PhotoAccess.allowed(photoStatus)}
    var cloudStatus:String {PhotoAccess.label(photoStatus)}
    func refreshAccess() {
        let status = PhotoAccess.status
        if status != photoStatus {photoStatus = status}
        if (status == .denied || status == .restricted) && prefs.approvedCloud {prefs.approvedCloud = false}
    }
    func requestPhotos() {
        guard !active else {return}
        refreshAccess()
        if photoStatus != .notDetermined {
            if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") { NSWorkspace.shared.open(url) }
            return
        }
        busy = true
        Task {
            _ = await PHPhotoLibrary.requestAuthorization(for:.readWrite)
            refreshAccess()
            busy = false
        }
    }
    @Published var meter = Meter()
    @Published var transfer:TransferSample?
    func sampleUpdate(_ id:UUID) -> @Sendable(TransferSample)->Void {
        { [weak self] value in Task { @MainActor in
            guard let self, self.current?.id == id,self.current?.job == .backup,!self.meter.success else {return}
            self.transfer = value
        }}
    }
    @Published var current:Entry?
    @Published var isOnline = true
    @Published var busy = false
    @Published var preparing = false
    @Published var probing = false
    @Published var healthUSB = false
    @Published var login = SMAppService.mainApp.status == .enabled
    @Published var filter = "Toutes"
    @Published var outcome = "Tous"
    @Published var days = 0
    @Published var measured = "Mesure en cours…"
    @Published var free:Int64?
    @Published var usbFree:Int64?
    @Published var verifyText = ""
    @Published var selectedEntry:Entry?
    @Published var versions = [LocalVersion]()
    @Published var versionID = ""
    @Published var versionWarning = ""
    @Published var finderAccess = ""
    @Published var stopping = false
    private var running:Runner?, jobTask:Task<Void,Never>?, timer:Timer?, usb:USBObserver?
    private var retryUSB:Task<Void,Never>?, queueUSB:[String:Date] = [:]
    private var network = NWPathMonitor(), observer:NSObjectProtocol?, sleepObserver:NSObjectProtocol?
    private var photoSession:PhotoSession?
    private var activity:NSObjectProtocol?
    private var waking:Task<Void,Never>?
    private var asleep = false
    @Published private(set) var photoPaused = false
    var phase:String { stopping ? "Arrêt en cours…" : photoPaused ? "En pause • Reprise au réveil…" : meter.phase }
    private var booted = false, writable = true, terminate = false
    var installed:Bool { Bundle.main.bundleURL.path == "/Applications/Apple Backup Manager.app" }
    var active:Bool { current != nil || preparing || busy }
    var phone:Phone? { phones.first{$0.id == selected} }
    var lastSync:Entry? { store.history.first{$0.job == .sync && $0.success && $0.path == prefs.photos} }
    var lastBackup:Entry? { store.history.first{$0.job == .backup && $0.success && (selected.isEmpty || $0.udid == selected)} }
    var usage = Usage()
    private var lastMeasure = Date.distantPast
    func persist() {
        guard writable else {return}
        do { try store.save(to:file) } catch { self.error = "Écriture de l’historique impossible. Vérifiez le disque." }
    }
    func start() {
        guard !booted else {return}
        booted = true
        signal(SIGPIPE,SIG_IGN)
        umask(0o077)
        do {
            try privateFolder(support)
            let saved = try Archive.load(file)
            store = saved
            refreshAccess()
            if installed { retireOldPhotoTool() }
        } catch { writable = false; self.error = "Données internes inaccessibles. L’état existant est préservé." }
        space()
        audit()
        network.pathUpdateHandler = { [weak self] path in Task { @MainActor in
            let before = self?.isOnline
            self?.isOnline = path.status == .satisfied
            if before == false && path.status == .satisfied { self?.schedule() }
        }}
        network.start(queue:DispatchQueue(label:"abm.reseau"))
        let center = NSWorkspace.shared.notificationCenter
        sleepObserver = center.addObserver(forName:NSWorkspace.willSleepNotification,object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated { self?.willSleep() }
        }
        observer = center.addObserver(forName:NSWorkspace.didWakeNotification,object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated { self?.didWake() }
        }
        usb = USBObserver { [weak self] in self?.usbChanged() }
        timer = Timer.scheduledTimer(withTimeInterval:15,repeats:true) { [weak self] _ in
            Task { @MainActor in self?.schedule(); self?.measure() }
        }
        timer?.tolerance = 2
        Task { try? await Task.sleep(for:.seconds(5)); measure() }
        refreshStats()
    }
    private func retireOldPhotoTool() {
        // Only retire the app-owned legacy package, never user media or Keychain entries.
        let old = engines.appendingPathComponent("Photos")
        let session = support.appendingPathComponent("Session")
        _ = rmdir(session.path) // only succeeds on an empty folder
        guard FinderBackup.directory(engines),FinderBackup.directory(old),
              let names = try? fm.contentsOfDirectory(atPath:old.path),
              Set(names) == Set(["icloudpd","LICENSE.md","versions.txt"]),
              names.allSatisfy({ (try? old.appendingPathComponent($0).resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])).map{$0.isRegularFile == true && $0.isSymbolicLink == false} ?? false })
        else {return}
        do {try fm.trashItem(at:old,resultingItemURL:nil)}
        catch {note = "L’ancien composant Photos est inactif. macOS n’a pas pu le placer dans la Corbeille."}
    }
    func space() {
        free = try? checkDestination(prefs.photoURL,minimum:0)
        usbFree = try? checkDestination(prefs.usbURL,minimum:0)
    }
    func measure() {
        let now = Usage(), elapsed = now.time.timeIntervalSince(usage.time)
        if elapsed < 1 {return}
        measured = sizeText(now.ram)+" résidents • "+String(format:"%.2f %% CPU sur %.0f s",(now.cpu-usage.cpu)*100/elapsed,elapsed)
        usage = now
    }
    private var statsTask:Task<Void,Never>?
    func refreshStats(rescan:Bool = true) {
        statsTask?.cancel()
        let url = prefs.photoURL
        guard !terminate else {return}
        statsTask = Task {
            let worker = Task.detached(priority:.utility) {
                (rescan ? try? scan(url,media:true) : nil,try? checkDestination(url,minimum:0))
            }
            let (stats,space) = await withTaskCancellationHandler(operation:{await worker.value},onCancel:{worker.cancel()})
            guard !Task.isCancelled,prefs.photoURL == url,photoSession == nil else {return}
            if rescan {store.totals = stats}
            free = space
        }
    }
    func audit() {
        guard !preparing else {return}
        preparing = true
        Task {
            let u = await Task.detached {
                let u = ["idevice_id","ideviceinfo","idevicepair","idevicebackup2"].allSatisfy{ (try? run(tool($0),["--version"]).contains("1.4.0")) == true }
                return u
            }.value
            healthUSB = u; preparing = false
            if u { detect() } else { statusUSB = "Moteur USB à vérifier" }
            schedule()
        }
    }
    func repair() {
        guard !active else {return}
        preparing = true; error = ""
        Task {
            let installer = Installer { s in Task { @MainActor in Manager.shared.note = s } }
            do { try await installer.installUSB() } catch { self.error = error.localizedDescription }
            note = ""; preparing = false; audit()
        }
    }
    func usbChanged() {
        retryUSB?.cancel()
        retryUSB = Task {
            for wait in [1,3,8] {
                do {try await Task.sleep(for:.seconds(wait))} catch {return}
                detect()
            }
        }
    }
    func detect(pair:Bool = false) {
        guard !probing,healthUSB,current?.job != .backup else {return}
        probing = true
        let id = selected
        Task {
            do {
                let list = try await Task.detached {
                    if pair && validID(id) { _ = try run(tool("idevicepair"),["-u",id,"pair"]) }
                    return try Phone.detect()
                }.value
                let old = Set(phones.map(\.id))
                phones = list
                if phone == nil { selected = list.first?.id ?? "" }
                statusUSB = list.isEmpty ? "Aucun iPhone connecté" : phone?.state ?? "Connecté"
                queueUSB = queueUSB.filter { k,_ in list.contains{$0.id==k} }
                if prefs.autoUSB && installed {
                    for d in list where !old.contains(d.id) && prefs.authorized[d.id] != nil {
                        queueUSB[d.id] = Date().addingTimeInterval(Double(prefs.delay))
                        if !d.paired { notify("Déverrouillez votre iPhone et confirmez la confiance.") }
                        Task { try? await Task.sleep(for:.seconds(prefs.delay)); schedule() }
                    }
                }
            } catch {
                statusUSB = pair ? "Confirmez la confiance sur l’iPhone, puis réessayez." : "Service USB indisponible. Rebranchez le câble."
                phones = []; selected = ""
            }
            probing = false
        }
    }
    func schedule() {
        guard !asleep,!terminate,installed,!active,writable else {return}
        if prefs.autoUSB {
            for (id,date) in queueUSB where date <= Date() {
                guard prefs.authorized[id] != nil,let device = phones.first(where:{$0.id==id}) else {queueUSB[id] = nil;continue}
                if !device.paired { if Date().timeIntervalSince(date) < 120 {detect()} else {queueUSB[id] = nil};continue }
                queueUSB[id] = nil
                let last = store.history.first{$0.udid == id && $0.success && $0.job == .backup}?.end ?? .distantPast
                if Date().timeIntervalSince(last) >= Double(prefs.hours*3600) {
                    selected = id; backup(force:false,automatic:true);return
                }
            }
        } else {queueUSB.removeAll()}
        refreshAccess()
        guard photoAllowed,isOnline,let due = nextPhotoDate,due <= Date() else {return}
        cloud(.sync,automatic:true)
    }
    var nextPhotoDate:Date? {prefs.nextPhotoDate(lastSuccess:lastSync?.end)}
    var photoScheduleText:String {
        guard prefs.autoCloud else {return "Désactivée"}
        guard photoAllowed else {return "Accès à Photos requis"}
        guard let due = nextPhotoDate else {return "Après la première sauvegarde complète"}
        if current?.job == .sync {return "Sauvegarde en cours"}
        if due <= Date() {return isOnline ? "En attente de démarrage" : "Au retour du réseau"}
        return dateText(due)
    }
    func notify(_ message:String) {
        guard prefs.notify else {return}
        let content = UNMutableNotificationContent()
        content.title = "Apple Backup Manager"; content.body = message; content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:UUID().uuidString,content:content,trigger:nil))
    }
    func toggleNotify(_ on:Bool) {
        if !on {prefs.notify = false;return}
        Task {
            prefs.notify = (try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])) ?? false
            if !prefs.notify {error = "Autorisez les notifications dans Réglages Système."}
        }
    }
    func setLogin(_ on:Bool) {
        do {
            if on {try SMAppService.mainApp.register()} else {try SMAppService.mainApp.unregister()}
            login = SMAppService.mainApp.status == .enabled
            if on && !login {error = "Validez l’ouverture de session dans Réglages Système."}
        } catch {self.error = "Réglage de session indisponible. Vérifiez les éléments d’ouverture."}
    }
    func ask(_ title:String,_ message:String,_ action:String)->Bool {
        let alert = NSAlert()
        alert.messageText = title;alert.informativeText = message
        alert.addButton(withTitle:action);alert.addButton(withTitle:"Annuler")
        return alert.runModal() == .alertFirstButtonReturn
    }
    func choose(_ photo:Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK,let url = panel.url else {return}
        do {
            _ = try checkDestination(url)
            guard !overlaps(url,mobileSync),!overlaps(url,photo ? prefs.usbURL:prefs.photoURL),!overlaps(url,support),!overlaps(url,Bundle.main.bundleURL),url.path != home.path else {throw Failure("Choisissez un dossier indépendant réservé à cette sauvegarde.")}
            if photo {
                var test = prefs; test.photos = url.path; try PhotoExport.validateRoot(test)
                prefs.photos = url.path; prefs.approvedCloud = false; prefs.mirrorID = nil; store.totals = nil
            } else { prefs.phone = url.path; prefs.autoUSB = false; prefs.authorized.removeAll() }
            space()
            if photo {refreshStats()}
        } catch { self.error = error.localizedDescription }
    }
    func open(_ url:URL) {
        if !fm.fileExists(atPath:url.path) || !NSWorkspace.shared.open(url) { error = "Dossier inaccessible. Vérifiez le disque." }
    }
    func begin(_ entry:Entry) -> Runner {
        error = ""; note = ""; meter = Meter(); transfer = nil; current = entry; stopping = false
        store.history.insert(entry,at:0)
        let runner = Runner(); running = runner
        return runner
    }
    func update(_ id:UUID) -> @Sendable(Meter)->Void {
        { [weak self] value in Task { @MainActor in
            guard let self, self.current?.id == id,!self.stopping else {return}
            self.meter = value
        }}
    }
    private func startActivity() {
        guard activity == nil else { return }
        activity = ProcessInfo.processInfo.beginActivity(options:[.userInitiated,.idleSystemSleepDisabled],reason:"Copie des originaux de Photos")
    }
    private func endActivity() {
        if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
    }
    private func willSleep() {
        asleep = true
        waking?.cancel()
        guard let photoSession,!stopping else { return }
        photoPaused = true
        photoSession.pause()
        endActivity()
    }
    private func didWake() {
        asleep = false
        if let session = photoSession,photoPaused,!stopping {
            waking?.cancel()
            waking = Task { [weak self] in
                do { try await Task.sleep(for:.seconds(3)) } catch { return }
                guard let self,!self.asleep,!self.stopping,self.photoSession === session else {return}
                self.startActivity()
                self.photoPaused = false
                session.resume()
            }
        }
        detect()
        schedule()
    }
    func stop() {
        guard current != nil,!stopping else {return}
        stopping = true
        waking?.cancel()
        if photoSession == nil {running?.stop()}
        jobTask?.cancel()
    }
    func finish(_ row:Entry,_ problem:Error? = nil) {
        let wasPhoto = photoSession != nil
        if wasPhoto {
            waking?.cancel()
            waking = nil
            endActivity()
            photoPaused = false
            photoSession = nil
        }
        var r = row
        r.end = Date()
        if let problem {
            let cancelled = problem is CancellationError
            r.result = cancelled ? "Interrompue":"Échec"
            r.detail = cancelled ? "Opération arrêtée." : (problem as? Failure)?.message ?? "Vérifiez les droits, le disque et les moteurs dans Réglages."
            if cancelled && wasPhoto {
                r.detail = row.job == .photoIndex ? "Activation annulée." : "Copie arrêtée. Les fichiers terminés sont conservés."
                if r.job == .sync { prefs.deferPhotosAfterStop(now:Date()) }
                note = r.detail
            } else if r.job == .sync {
                prefs.failures += 1
                prefs.deferPhotosAfterStop(now:Date())
            }
            if !cancelled || !wasPhoto {error = r.detail}
            if !cancelled {notify(r.detail)}
        } else {
            r.result = "Réussite"
            note = r.detail
            if row.job == .backup && !prefs.finderEnabled {notify("Copie locale iPhone terminée.")}
            if row.job == .finder {notify("Copie comparée. Vérifiez sa présence dans le Finder.")}
        }
        if let i = store.history.firstIndex(where:{$0.id == r.id}) {store.history[i] = r}
        current = nil; transfer = nil; running = nil; jobTask = nil; stopping = false
        if wasPhoto { refreshStats(rescan:problem != nil) } else { space() }
        measure()
        if row.job == .backup {detect()}
        if terminate {NSApp.reply(toApplicationShouldTerminate:true)}
    }
    func quit()->NSApplication.TerminateReply {
        if current != nil {
            if !ask("Une opération est en cours","Arrêter le moteur et quitter après son arrêt ?","Arrêter et quitter") {return .terminateCancel}
            terminate = true; stop(); return .terminateLater
        }
        return .terminateNow
    }
    func setPhotoMirror(_ enabled:Bool) {
        guard !active,writable else {return}
        if enabled {
            guard prefs.mirrorID == nil else {return}
            refreshAccess()
            guard photoStatus == .authorized else {
                error = "Autorisez l’accès complet à Photos pour suivre les suppressions."
                tab = .cloud
                return
            }
            cloud(.photoIndex)
        } else {
            prefs.mirrorID = nil
            note = "Suivi désactivé. Les copies déjà présentes seront conservées."
        }
    }
    func cloud(_ job:Job,automatic:Bool = false) {
        guard !asleep,!active,writable,job == .sample || job == .sync || job == .photoIndex else {return}
        refreshAccess()
        guard photoAllowed else {if !automatic {tab = .cloud};return}
        space()
        if job == .sync && !prefs.approvedCloud {
            guard !automatic,let free,free > reserve else {error = "Dossier inaccessible ou espace insuffisant.";return}
            let scope = photoStatus == .limited ? "Seuls les éléments autorisés seront inclus." : "Les originaux visibles seront copiés dans le dossier choisi."
            guard ask("Sauvegarder la photothèque avec PhotoKit ?", "\(scope) \(sizeText(free)) libres. Photos peut télécharger des originaux depuis iCloud. \(prefs.mirrorID == nil ? "Les fichiers déjà exportés sont conservés." : "Les copies des éléments supprimés dans Photos iront dans la Corbeille du Mac.") \(prefs.autoCloud ? "Après une première réussite, vérification \((prefs.photoSchedule ?? PhotoSchedule()).description.lowercased()).":"")","Sauvegarder") else {return}
        }
        guard !asleep,!active else {return}
        let p = prefs
        var row = Entry(job:job,path:p.photos)
        row.mode = job == .sample ? "PhotoKit • 3 éléments maximum" : "PhotoKit • Inventaire"
        let startingMirror = job == .photoIndex ? UUID() : nil
        if startingMirror != nil {row.mode = "PhotoKit • Inventaire sans transfert"}
        _ = begin(row)
        statsTask?.cancel()
        let session = PhotoSession()
        photoSession = session
        startActivity()
        let exporter = PhotoExport(prefs:p,session:session,sample:job == .sample,startingMirror:startingMirror,update:update(row.id))
        let task = Task.detached(priority:.utility) {try await exporter.run()}
        jobTask = Task {
            do {
                let (m,stats,report) = try await withTaskCancellationHandler(operation:{try await task.value},onCancel:{task.cancel()})
                try Task.checkCancellation()
                if job == .sync {prefs.approvedCloud = true; prefs.failures = 0; prefs.nextTry = .distantPast}
                store.totals = stats
                row.files = m.files; row.transferred = m.bytes
                row.detail = "\(m.files ?? 0) nouveau(x) fichier(s). "+(photoStatus == .limited ? "Accès limité. ":"")+(job == .sample ? "Essai terminé.":"Sauvegarde terminée.")
                if let startingMirror {
                    prefs.mirrorID = startingMirror
                    row.detail = report
                } else if !report.isEmpty {row.detail += " "+report}
                finish(row)
            } catch {
                if !Task.isCancelled { refreshAccess() }
                finish(row,Task.isCancelled ? CancellationError() : error)
            }
        }
    }
    func backup(force:Bool,automatic:Bool = false) {
        guard !active,writable,healthUSB,let device = phone,device.paired else {return}
        let p = prefs
        space()
        let folder = p.usbURL.appendingPathComponent(device.id)
        let full = force || !fm.fileExists(atPath:folder.path)
        if !automatic {
            guard let usbFree,usbFree > reserve else {error = "Vérifiez la destination et l’espace disponible.";return}
            guard ask(full ? "Lancer une copie complète ?" : "Mettre à jour la sauvegarde ?", "\(device.name) • \(sizeText(usbFree)) libres. Stockage utilisé sur l’iPhone ≈ \(sizeText(device.used)). Le volume transféré dépend d’iOS. Ne lancez pas de sauvegarde Finder en parallèle.\n\(p.finderEnabled ? "Une copie datée sera aussi préparée dans le dossier du Finder. Les versions existantes seront conservées." : "Copie locale uniquement.")","Sauvegarder") else {return}
        } else if p.authorized[device.id] == nil || !store.history.contains(where:{$0.udid == device.id && $0.job == .backup && $0.success && $0.path == folder.path}) {return}
        queueUSB[device.id] = nil
        var row = Entry(job:.backup,device:device.name,udid:device.id,path:folder.path)
        let runner = begin(row),progress = update(row.id)
        let reportSample = sampleUpdate(row.id)
        let task = Task.detached(priority:.utility) { () throws -> (Meter,Snapshot,Int64,URL?) in
            guard !p.encryptedOnly || device.encrypted == true else {throw Failure("Chiffrement non confirmé. Activez le chiffrement local dans Finder puis reconnectez l’iPhone.")}
            _ = try checkDestination(p.usbURL,minimum:reserve+(full ? max(0,device.used ?? 0):0))
            let tx = try Transaction(p.usbURL,device.id,force:force)
            var submitted = false
            defer { if !submitted { try? fm.removeItem(at:tx.stage) } }
            let args = ["-u",device.id,"backup"]+(tx.full ? ["--full"]:[])+[tx.stage.path]
            let monitor = TransferSample.monitor(tx.candidate,report:reportSample)
            defer {monitor.cancel()}
            let m = try runner.execute(tool("idevicebackup2"),args,update:progress)
            monitor.cancel()
            try Task.checkCancellation()
            var checking = m
            checking.phase = "Vérification et mesure sur disque"; checking.percent = nil
            progress(checking)
            let snapshot = try Snapshot.read(tx.candidate,id:device.id)
            try FinderBackup.validate(LocalVersion(source:tx.candidate,snapshot:snapshot))
            let (snap,bytes,old) = try tx.commit(requireEncryption:p.encryptedOnly)
            submitted = true
            return (m,snap,bytes,old)
        }
        jobTask = Task {
            do {
                let (m,snap,bytes,old) = try await withTaskCancellationHandler(operation:{try await task.value},onCancel:{task.cancel()})
                row.encrypted = snap.encrypted;row.bytes = bytes;row.files = m.files
                row.mode = m.mode.isEmpty ? (full ? "Complète":"Mise à jour") : m.mode
                row.detail = "Copie locale contrôlée."+(old.map{" Version précédente dans "+$0.lastPathComponent} ?? "")
                let shouldPublish = p.finderEnabled && !terminate && !stopping
                if shouldPublish {versionID = folder.path}
                finish(row)
                if shouldPublish {
                    prepareFinder(LocalVersion(source:folder,snapshot:snap),automatic:true)
                } else if p.finderEnabled {
                    note = "Copie locale terminée. Préparation pour le Finder interrompue."
                }
            } catch {finish(row,error)}
        }
    }
}

extension Manager {
    var chosenVersion:LocalVersion? { versions.first{$0.id == versionID} }
    var lastFinder:Entry? {
        guard let v = chosenVersion else {return nil}
        return store.history.first{$0.job == .finder && $0.path == finderRoot.appendingPathComponent(v.archiveName).path}
    }
    func listVersions() {
        let url = prefs.usbURL
        Task {
            do {
                let found = try await Task.detached(priority:.utility) {try LocalVersion.versions(in:url)}.value
                guard url == prefs.usbURL else {return}
                versions = found
                if chosenVersion == nil {
                    versionID = found.first(where:{$0.device == selected})?.id ?? found.first?.id ?? ""
                }
                versionWarning = ""
            } catch {
                versions = []; versionID = ""
                versionWarning = "Lecture des versions impossible. Vérifiez le dossier de sauvegarde iPhone."
            }
        }
    }
    func testFinderAccess(choose:Bool = false) {
        if choose {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.directoryURL = finderRoot
            panel.prompt = "Autoriser Backup"
            panel.message = "Sélectionnez le dossier Backup de MobileSync. Aucun autre dossier ne sera utilisé."
            guard panel.runModal() == .OK, let url = panel.url else {return}
            guard url.standardizedFileURL.path == finderRoot.standardizedFileURL.path else {
                finderAccess = "Dossier différent de MobileSync/Backup. Aucun changement."
                return
            }
        }
        do {
            try FinderBackup().access()
            finderAccess = "Dossier lisible et déclaré accessible en écriture. Aucun fichier créé par ce test."
        } catch {finderAccess = error.localizedDescription}
    }
    func prepareFinder(_ version:LocalVersion,automatic:Bool = false,verifyOnly:Bool = false) {
        guard !active,writable else {return}
        if !automatic && !verifyOnly {
            guard ask("Préparer cette version pour le Finder ?",version.label+"\nUne archive datée sera ajoutée si elle est absente. Aucun iPhone ne sera effacé ou restauré.","Préparer") else {return}
        }
        let target = finderRoot.appendingPathComponent(version.archiveName)
        var row = Entry(job:.finder,udid:version.device,path:target.path)
        row.mode = verifyOnly ? "Comparaison seule" : "Préparation et comparaison"
        row.encrypted = version.snapshot.encrypted
        _ = begin(row)
        let progress = update(row.id)
        let worker = Task.detached(priority:.utility) {
            try FinderBackup().publish(version,verifyOnly:verifyOnly,onRead:{ phase,count,bytes,total in
                let value = total > 0 ? min(100,100*Double(bytes)/Double(total)) : nil
                progress(Meter(phase:phase,percent:value,files:count,bytes:bytes))
            }) { phase,count in
                progress(Meter(phase:phase,files:count))
            }
        }
        jobTask = Task {
            do {
                _ = try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                row.detail = "Copie identique à l’original (SHA-256). Reconnaissance à confirmer dans le Finder. Restauration non testée."
                finish(row)
            } catch {
                let reason = (error as? Failure)?.message ?? "Vérifiez les droits sur MobileSync et l’espace disque."
                finish(row,error is CancellationError ? error : Failure("Copie locale conservée. "+reason))
            }
        }
    }
}
