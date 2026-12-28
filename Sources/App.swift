import SwiftUI
import Photos
import AppKit
import ServiceManagement

final class Delegate:NSObject,NSApplicationDelegate {
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply { Manager.shared.quit() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool {false}
    func applicationDidFinishLaunching(_ notification:Notification) { Manager.shared.start() }
}

@main struct AppleBackup:App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    @StateObject var m = Manager.shared
    @AppStorage("menu") var menu = true
    var body:some Scene {
        Window("Apple Backup Manager",id:"principal") {
            MainView(m:m)
                .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in m.refreshAccess() }
                .environment(\.locale,Locale(identifier:"fr_FR"))
                .preferredColorScheme(m.prefs.appearance == "Clair" ? .light : (m.prefs.appearance == "Sombre" ? .dark:nil))
                .frame(minWidth:815,minHeight:550)
        }.defaultSize(width:1010,height:695).windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing:.appSettings) { OpenWindowButton(m:m,target:.settings).keyboardShortcut(",",modifiers:.command) }
            CommandGroup(after:.windowArrangement){OpenWindowButton(m:m,target:.overview).keyboardShortcut("1",modifiers:.command)}
        }
        MenuBarExtra("Apple Backup Manager",systemImage:m.active ? "arrow.triangle.2.circlepath":"externaldrive.badge.checkmark",isInserted:$menu) {
            OpenWindowButton(m:m,target:m.tab)
            Divider()
            if let row = m.current {
                Text(row.job.label+" • "+m.phase+(m.meter.percent.map{" \(Int($0)) %"} ?? ""))
                if let sample = m.transfer,!m.meter.success { Text(sizeText(sample.bytes)+" reçus • "+String(sample.files)+" fichiers") }
                else if row.job == .backup, m.meter.isBatch {Text("Lot en cours • "+m.meter.batchVolume)}
                Button("Arrêter"){m.stop()}.disabled(m.stopping)
                Divider()
            }
            Text(m.cloudStatus)
            Text("Photos • "+dateText(m.lastSync?.end))
            Button("Sauvegarder les photos"){m.cloud(.sync)}.disabled(m.active || !m.photoAllowed)
            Divider()
            Text(m.statusUSB)
            Text("iPhone • "+dateText(m.lastBackup?.end))
            Button("Sauvegarder maintenant"){m.backup(force:false)}.disabled(m.active || m.phone?.paired != true)
            Divider()
            OpenWindowButton(m:m,target:.settings)
            Button("Quitter"){NSApp.terminate(nil)}.keyboardShortcut("q")
        }
    }
}
struct OpenWindowButton:View {
    @Environment(\.openWindow) var openWindow
    @ObservedObject var m:Manager
    let target:Tab
    var body:some View {
        Button(target == .settings ? "Réglages…":"Ouvrir Apple Backup Manager") {
            m.tab = target;openWindow(id:"principal");NSApp.activate(ignoringOtherApps:true)
        }
    }
}
struct Panel<Content:View>:View {
    @ViewBuilder let content:Content
    var body:some View {
        VStack(alignment:.leading,spacing:14) {content}
            .frame(maxWidth:.infinity,alignment:.leading).padding(20)
            .background(.background,in:RoundedRectangle(cornerRadius:18,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:18,style:.continuous).stroke(.primary.opacity(0.09)))
    }
}
struct Badge:View {
    let icon:String
    var color:Color = .blue
    var body:some View {
        Image(systemName:icon).font(.system(size:22,weight:.medium))
            .foregroundStyle(.white).frame(width:45,height:45).background(color.gradient,in:RoundedRectangle(cornerRadius:13))
    }
}
struct Stat:View {
    let title,value,icon:String
    init(_ title:String,_ value:String,_ icon:String) { self.title = title;self.value = value;self.icon = icon }
    var body:some View {
        VStack(alignment:.leading,spacing:7){
            Label(title,systemImage:icon).foregroundStyle(.secondary).font(.callout)
            Text(value).font(.system(size:25,weight:.semibold,design:.rounded)).lineLimit(1).minimumScaleFactor(0.65).monospacedDigit()
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}
struct MainView:View {
    @ObservedObject var m:Manager
    @AppStorage("menu") var menu = true
    var p:Preferences {m.prefs}
    func pref<T>(_ key:WritableKeyPath<Preferences,T>)->Binding<T> {
        Binding(get:{m.prefs[keyPath:key]},set:{m.prefs[keyPath:key] = $0})
    }
    var body:some View {
        NavigationSplitView {
            List(selection:$m.tab) {
                ForEach(Tab.allCases,id:\.self){ t in Label(t.rawValue,systemImage:t.icon).tag(t).padding(.vertical,4) }
            }.listStyle(.sidebar).navigationSplitViewColumnWidth(min:195,ideal:212,max:275)
            .safeAreaInset(edge:.bottom){
                HStack(spacing:8) {
                    Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:36,height:36)
                    VStack(alignment:.leading,spacing:3){
                        Text("Backup Manager").font(.headline)
                        Text(m.active ? "Opération en cours":"Sur ce Mac").font(.caption).foregroundStyle(.secondary)
                    };Spacer()
                }.padding(16)
            }
        } detail: {
            ScrollView {
                VStack(alignment:.leading,spacing:17) {
                    HStack {
                        Text(m.tab.rawValue).font(.system(size:28,weight:.bold)).accessibilityAddTraits(.isHeader)
                        Spacer()
                        if !m.isOnline {Label("Hors ligne",systemImage:"wifi.slash").foregroundStyle(.orange)}
                    }
                    if !m.error.isEmpty { banner(m.error,true) }
                    else if !m.note.isEmpty {banner(m.note,false)}
                    if m.preparing {ProgressView("Vérification des composants…").controlSize(.small)}
                    if m.current != nil {progress}
                    Group {
                        switch m.tab {
                        case .overview:overview
                        case .cloud:photos
                        case .phone:phone
                        case .restore:restoration
                        case .history:history
                        case .settings:settings
                        }
                    }.transition(.opacity)
                }.frame(maxWidth:950,alignment:.leading).padding(27).frame(maxWidth:.infinity)
            }.background(Color(nsColor:.windowBackgroundColor).opacity(0.55))
            .navigationTitle("Apple Backup Manager")
            .toolbar {
                ToolbarItem {Button{m.refreshAccess();m.space();m.detect();m.refreshStats();if m.tab == .restore {m.listVersions()}} label:{Label("Actualiser",systemImage:"arrow.clockwise")}.disabled(m.active || m.probing)}
            }
        }.animation(.easeInOut(duration:0.18),value:m.tab)
        .sheet(item:$m.selectedEntry){item in
            VStack(alignment:.leading,spacing:15) {
                Text(item.job.label).font(.title2.bold())
                entryDetails(item)
                HStack{Spacer();Button("Fermer"){m.selectedEntry = nil}.keyboardShortcut(.defaultAction)}
            }.padding(24).frame(width:500)
        }
    }
    func banner(_ message:String,_ warning:Bool)->some View {
        HStack {
            Image(systemName:warning ? "exclamationmark.triangle.fill":"info.circle.fill").foregroundStyle(warning ? Color.orange:.blue)
            Text(message).textSelection(.enabled); Spacer()
            Button {m.error = "";m.note = ""} label:{Image(systemName:"xmark")}.buttonStyle(.plain)
        }.padding(12).background((warning ? Color.orange:Color.blue).opacity(0.09),in:RoundedRectangle(cornerRadius:12))
    }
    @ViewBuilder var progress:some View {
        if let row = m.current {
            Panel {
                HStack{Label(row.job.label,systemImage:"arrow.triangle.2.circlepath").font(.headline);Spacer();Button("Arrêter"){m.stop()}.disabled(m.stopping)}
                LiveProgress(job:row.job,start:row.start,meter:m.meter,sample:m.transfer,phase:m.phase)
                if !m.meter.file.isEmpty {Text(m.meter.file).lineLimit(1).truncationMode(.middle)}
            }
        }
    }
    var totals:some View {
        HStack(spacing:16) {
            Stat("Photos",m.store.totals.map{String($0.photos)} ?? "—","photo")
            Divider()
            Stat("Vidéos",m.store.totals.map{String($0.videos)} ?? "—","video")
            Divider()
            Stat("Médias",sizeText(m.store.totals?.bytes),"internaldrive")
            Divider()
            Stat("Disponibles",sizeText(m.free),"externaldrive")
        }.frame(height:65)
    }
    func title(_ text:String,_ status:String,_ icon:String,_ color:Color)->some View {
        HStack(spacing:12){Badge(icon:icon,color:color);VStack(alignment:.leading,spacing:4){
            Text(text).font(.title3.bold());Text(status).foregroundStyle(.secondary).font(.callout)
        };Spacer()}
    }
    var overview:some View {
        VStack(spacing:18) {
            if !m.preparing && !m.healthUSB {
                Button("Vérifier les composants dans Réglages"){m.tab = .settings}
            }
            if m.free == nil || m.usbFree == nil {Label("Un dossier est inaccessible. Vérifiez sa destination.",systemImage:"externaldrive.badge.exclamationmark").foregroundStyle(.orange)}
            Panel {
                title("Photos",m.cloudStatus,"photo.on.rectangle.angled",.blue)
                totals
                Divider()
                HStack {
                    VStack(alignment:.leading,spacing:4){Text("Dernière sauvegarde photo").foregroundStyle(.secondary);Text(dateText(m.lastSync?.end)).fontWeight(.medium)}
                    Spacer()
                    Button(m.photoAllowed ? "Sauvegarder les photos":"Configurer Photos"){
                        if m.photoAllowed {m.cloud(.sync)} else {m.tab = .cloud}
                    }.buttonStyle(.borderedProminent).controlSize(.large).disabled(m.active)
                }
            }
            Panel {
                title(m.phone?.name ?? "Sauvegarde iPhone",m.statusUSB,"iphone",.indigo)
                HStack {
                    VStack(alignment:.leading,spacing:5){Text("Dernière sauvegarde").foregroundStyle(.secondary);Text(dateText(m.lastBackup?.end)).fontWeight(.medium)}
                    Spacer()
                    if let b = m.lastBackup {Text(sizeText(b.bytes)).font(.title3.bold())}
                    Button(m.phone?.paired == true ? "Sauvegarder maintenant":"Voir les appareils"){
                        if m.phone?.paired == true {m.backup(force:false)} else {m.tab = .phone}
                    }.controlSize(.large).disabled(m.active)
                }
            }
            HStack{
                Label(m.current == nil ? "Aucun transfert en cours":"Transfert en cours",systemImage:"waveform.path.ecg").foregroundStyle(.secondary)
                Spacer();Button("Voir l’historique"){m.tab = .history}.buttonStyle(.link)
            }.padding(.horizontal,4)
        }
    }
    func destination(_ photo:Bool)->some View {
        Panel {
            HStack {
                Label("Destination",systemImage:"folder.fill").font(.headline)
                Spacer();Text(sizeText(photo ? m.free:m.usbFree)+" libres").foregroundStyle(.secondary)
            }
            Text(photo ? p.photos:p.phone).font(.callout).textSelection(.enabled)
            HStack {
                Button("Ouvrir le dossier"){m.open(photo ? p.photoURL:p.usbURL)}
                Button("Modifier…"){m.choose(photo)}.disabled(m.active)
            }
        }
    }
    var photos:some View {
        VStack(spacing:16) {
            Panel {
                title("Photothèque du Mac",m.cloudStatus,"photo.on.rectangle.angled",.blue)
                Text("PhotoKit utilise la photothèque système de ce Mac. Si Photos iCloud est activé, Photos récupère aussi les originaux en ligne. Aucun identifiant Apple à saisir.").foregroundStyle(.secondary)
                if m.photoStatus == .limited {
                    Label("La sauvegarde couvrira uniquement les éléments autorisés.",systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
                }
                HStack {
                    Button(m.photoStatus == .notDetermined ? "Autoriser l’accès à Photos…" : "Gérer l’accès dans macOS…") {m.requestPhotos()}
                        .disabled(m.active)
                    Button("Ouvrir Photos") {
                        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.apple.Photos") {
                            NSWorkspace.shared.openApplication(at:url,configuration:NSWorkspace.OpenConfiguration())
                        }
                    }
                }
            }.onAppear {m.refreshAccess()}
            Panel {
                Text("Copies dans le dossier de sauvegarde").font(.headline)
                totals
                Text("Originaux et vidéos des Live Photos. Les éléments masqués sont exclus. L’essai copie les 3 éléments les plus récents, vidéos comprises.").foregroundStyle(.secondary)
                Text("Pendant la copie, l’écran peut s’éteindre. Si le Mac est mis en veille, la copie reprend au réveil. Arrêter annule cette reprise.").font(.callout).foregroundStyle(.secondary)
                mirrorControl
                LabeledContent("Dernière sauvegarde photo",value:dateText(m.lastSync?.end))
                LabeledContent("Nouveaux fichiers",value:m.lastSync?.files.map(String.init) ?? "—")
                LabeledContent("Automatisation",value:p.autoCloud ? plan.description : "Désactivée")
                if p.autoCloud {LabeledContent("Prochaine sauvegarde",value:m.photoScheduleText)}
                Button("Régler la fréquence…"){m.tab = .settings}
                HStack {
                    Button("Essayer sur 3 éléments"){m.cloud(.sample)}
                    Button("Sauvegarder les photos"){m.cloud(.sync)}.buttonStyle(.borderedProminent)
                }.disabled(!m.photoAllowed || m.active)
            }
            destination(true)
        }
    }
    var phone:some View {
        VStack(spacing:16) {
            Panel {
                HStack {
                    title(m.phone?.name ?? "Connexion USB",m.statusUSB,"iphone",.indigo)
                    Button("Détecter"){m.detect()}.disabled(m.probing || m.active)
                }
                if m.phones.count > 1 {Picker("Appareil",selection:$m.selected){ForEach(m.phones){d in Text(d.name+" • "+d.id.suffix(6)).tag(d.id)}}.disabled(m.active)}
                if let d = m.phone {
                    if d.paired {
                        LabeledContent("Modèle",value:d.model+" • iOS "+d.ios)
                        LabeledContent("Capacité",value:sizeText(d.capacity))
                        LabeledContent("Identifiant",value:d.id).textSelection(.enabled)
                        LabeledContent("Chiffrement demandé par iOS",value:d.encrypted.map{$0 ? "Oui":"Non"} ?? "Inconnu")
                        HStack{
                            Button("Sauvegarder maintenant"){m.backup(force:false)}.buttonStyle(.borderedProminent)
                            Button("Forcer une copie complète…"){m.backup(force:true)}
                        }.disabled(m.active)
                        Toggle("Autoriser cet iPhone pour les sauvegardes automatiques",isOn:Binding(get:{p.authorized[d.id] != nil},set:{m.prefs.authorized[d.id] = $0 ? d.name:nil})).disabled(m.active)
                    } else {Button("Demander le jumelage"){m.detect(pair:true)}.disabled(m.probing)}
                } else {
                    Text("Branchez l’iPhone avec un câble USB de données. Déverrouillez-le et acceptez « Faire confiance » si iOS le demande.").foregroundStyle(.secondary)
                }
            }
            if let b = m.lastBackup {
                Panel {
                    Text("Dernière sauvegarde réussie").font(.headline)
                    entryDetails(b)
                    Button("Consulter les détails"){m.selectedEntry = b}
                }
            }
            Panel {
                HStack {
                    Label("Copie pour le Finder",systemImage:"arrow.counterclockwise.circle").font(.headline)
                    Spacer()
                    Button("Restauration…"){m.tab = .restore}
                }
                Text(p.finderEnabled ? "Préparation automatique après chaque sauvegarde locale.":"Préparation manuelle uniquement.").foregroundStyle(.secondary)
            }
            destination(false)
            Panel {
                Label("Contenu et chiffrement",systemImage:"lock.shield").font(.headline)
                Text("La copie iOS peut exclure des données déjà synchronisées avec iCloud. Activez « Chiffrer la sauvegarde locale » dans Finder pour inclure notamment les mots de passe et les données Santé. Conservez ce mot de passe, indispensable à la restauration.").foregroundStyle(.secondary)
                Toggle("Exiger le chiffrement avant chaque copie",isOn:pref(\.encryptedOnly)).disabled(m.active)
            }
        }
    }
    func entryDetails(_ e:Entry)->some View {
        VStack(alignment:.leading,spacing:8) {
            if !e.device.isEmpty {LabeledContent("Appareil",value:e.device)}
            LabeledContent("Début",value:dateText(e.start))
            LabeledContent("Fin",value:dateText(e.end))
            LabeledContent("Durée",value:elapsedText((e.end ?? Date()).timeIntervalSince(e.start)))
            if !e.mode.isEmpty {LabeledContent("Type",value:e.mode)}
            if e.job == .backup || e.job == .finder {
                if e.job == .backup {LabeledContent("Taille allouée sur disque",value:sizeText(e.bytes))}
                LabeledContent("Chiffrement",value:e.encrypted.map{$0 ? "Oui":"Non"} ?? "Inconnu")
            }
            LabeledContent("Volume transféré",value:e.transferred.map{sizeText($0)} ?? "Non communiqué")
            LabeledContent("Fichiers",value:e.files.map(String.init) ?? "Non communiqué")
            Text(e.result+" • "+e.detail).foregroundStyle(.secondary)
            if !e.path.isEmpty {Text(e.path).font(.caption).textSelection(.enabled)}
        }
    }
    var history:some View {
        let rows = m.store.history.filter{e in
            (m.filter == "Toutes" || e.job.label == m.filter) && (m.outcome == "Tous" || e.result == m.outcome) && (m.days == 0 || Date().timeIntervalSince(e.start)<Double(m.days*86400))
        }
        return VStack(alignment:.leading,spacing:14) {
            HStack {
                Picker("Opération",selection:$m.filter){Text("Toutes").tag("Toutes");ForEach(Job.allCases.filter{$0 != .auth || m.store.history.contains(where:{$0.job == .auth})},id:\.self){Text($0.label).tag($0.label)}}
                Picker("Résultat",selection:$m.outcome){ForEach(["Tous","Réussite","Échec","En cours","Interrompue"],id:\.self){Text($0)}}
                Picker("Période",selection:$m.days){Text("Tout").tag(0);Text("24 h").tag(1);Text("7 jours").tag(7);Text("30 jours").tag(30)}
            }.labelsHidden()
            Text("Ce journal retrace les opérations. Il ne garantit pas la disponibilité actuelle des anciennes copies.").foregroundStyle(.secondary)
            if rows.isEmpty {ContentUnavailableView("Aucune opération",systemImage:"clock.arrow.circlepath",description:Text("Les prochaines opérations apparaîtront ici.")).padding(.top,40)}
            LazyVStack {
                ForEach(rows){e in
                    Panel {
                        HStack {
                            Image(systemName:e.success ? "checkmark.circle.fill":"circle").foregroundStyle(e.success ? Color.green:.orange)
                            VStack(alignment:.leading){Text(e.job.label).bold();Text(dateText(e.start)).foregroundStyle(.secondary)}
                            Spacer();Text(e.result);Button("Détails"){m.selectedEntry = e}
                        }
                    }
                }
            }
        }
    }
    var plan:PhotoSchedule { p.photoSchedule ?? PhotoSchedule() }
    func scheduleField<T>(_ key:WritableKeyPath<PhotoSchedule,T>)->Binding<T> {
        Binding(get:{plan[keyPath:key]},set:{value in
            var updated = plan
            updated[keyPath:key] = value
            m.prefs.setPhotoSchedule(updated)
        })
    }
    // A reference day without a daylight-saving transition lets the user
    // select every wall time, even while configuring a future date.
    var timeOfDay:Binding<Date> {
        Binding(get:{
            Calendar.current.date(from:DateComponents(year:2001,month:1,day:15,hour:plan.hour,minute:plan.minute)) ?? Date()
        },set:{date in
            var updated = plan
            updated.hour = Calendar.current.component(.hour,from:date)
            updated.minute = Calendar.current.component(.minute,from:date)
            m.prefs.setPhotoSchedule(updated)
        })
    }
    var mirrorControl:some View {
        VStack(alignment:.leading,spacing:6) {
            Toggle("Suivre les suppressions de Photos et d’iCloud",isOn:Binding(
                get:{p.mirrorID != nil},set:{m.setPhotoMirror($0)}))
                .toggleStyle(.switch).disabled(m.active)
            Text("À chaque sauvegarde complète, les copies des photos et vidéos supprimées depuis l’activation vont dans la Corbeille du Mac. L’essai sur 3 éléments ne retire rien.")
                .font(.callout).foregroundStyle(.secondary)
            if p.mirrorID != nil && m.photoStatus != .authorized {
                Text("Suivi suspendu. Accès complet à Photos requis.").foregroundStyle(.orange)
            }
        }
    }
    var photoPlanning:some View {
        VStack(alignment:.leading,spacing:10) {
            Toggle("Sauvegarder automatiquement après la première copie complète",isOn:Binding(
                get:{p.autoCloud},set:{enabled in
                    var updated = p
                    updated.autoCloud = enabled
                    if enabled {updated.setPhotoSchedule(plan)}
                    m.prefs = updated
                }))
            if p.autoCloud {
                Picker("Fréquence",selection:scheduleField(\.frequency)) {
                    ForEach(PhotoFrequency.allCases,id:\.self){Text($0.label).tag($0)}
                }.pickerStyle(.segmented).labelsHidden().accessibilityLabel("Fréquence des sauvegardes photo")
                HStack(spacing:18) {
                    if plan.frequency == .weekly {
                        Picker("Jour",selection:scheduleField(\.weekday)) {
                            ForEach(PhotoSchedule.weekdays,id:\.self){Text(PhotoSchedule.dayName($0)).tag($0)}
                        }.fixedSize()
                    } else if plan.frequency == .monthly {
                        Picker("Jour du mois",selection:scheduleField(\.monthDay)) {
                            ForEach(1...31,id:\.self){Text($0 == 1 ? "1er" : String($0)).tag($0)}
                        }.fixedSize()
                    }
                    DatePicker("Heure",selection:timeOfDay,displayedComponents:.hourAndMinute).fixedSize()
                }
                if plan.frequency == .monthly && plan.monthDay > 28 {
                    Text("Pour les mois plus courts, la copie aura lieu le dernier jour du mois.").font(.callout).foregroundStyle(.secondary)
                }
                LabeledContent("Prochaine sauvegarde",value:m.photoScheduleText)
                Text("Si le Mac est en veille, la copie attend le réveil. L’app doit rester ouverte, même en arrière-plan.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
    var settings:some View {
        VStack(spacing:16) {
            Panel {
                Text("Général").font(.headline)
                Picker("Apparence",selection:pref(\.appearance)){ForEach(["Système","Clair","Sombre"],id:\.self){Text($0)}}.pickerStyle(.segmented)
                Toggle("Ouvrir à l’entrée en session",isOn:Binding(get:{m.login},set:m.setLogin)).disabled(!m.installed)
                Toggle("Afficher dans la barre des menus",isOn:$menu)
                Toggle("Notifications de sauvegarde et alertes",isOn:Binding(get:{p.notify},set:m.toggleNotify))
            }
            Panel {
                Text("Photos • PhotoKit").font(.headline)
                photoPlanning
                Divider()
                mirrorControl
                Divider()
                Picker("Classement",selection:Binding(get:{p.layout},set:{m.prefs.layout = $0;m.prefs.approvedCloud = false;m.prefs.mirrorID = nil})){ForEach(Layout.allCases,id:\.self){Text($0.rawValue).tag($0)}}
                Picker("Médias",selection:Binding(get:{p.media},set:{m.prefs.media = $0;m.prefs.approvedCloud = false;m.prefs.mirrorID = nil})){ForEach(Media.allCases,id:\.self){Text($0.rawValue).tag($0)}}
                Text("Changer le dossier, le classement ou les médias désactive le suivi des suppressions et nécessite une nouvelle sauvegarde manuelle.").font(.callout).foregroundStyle(.secondary)
                Button("Accès et destination…"){m.tab = .cloud}
            }
            Panel {
                Text("Sauvegarde iPhone").font(.headline)
                Toggle("Sauvegarder au branchement USB",isOn:pref(\.autoUSB))
                Stepper("Délai de \(p.delay) secondes",value:pref(\.delay),in:0...600,step:5)
                Picker("Fréquence minimale",selection:pref(\.hours)){ForEach([0,1,6,12,24,48,168],id:\.self){Text($0 == 0 ? "Chaque connexion":"\($0) h").tag($0)}}
                Text("Seuls les iPhone autorisés avec une première sauvegarde réussie ici sont éligibles. Toutes les versions précédentes sont conservées. Surveillez l’espace libre.").foregroundStyle(.secondary)
                ForEach(p.authorized.keys.sorted(),id:\.self){id in
                    HStack {Text((p.authorized[id] ?? "")+" • "+id.suffix(6));Spacer(); Button("Retirer l’autorisation"){m.prefs.authorized[id] = nil}}
                }
                Button("Appareils, chiffrement et destination…"){m.tab = .phone}
            }
            Panel {
                Text("Composants et diagnostic").font(.headline)
                LabeledContent("PhotoKit • macOS",value:m.cloudStatus)
                LabeledContent("libimobiledevice 1.4.0",value:m.healthUSB ? "Vérifié":"À vérifier")
                Text(m.measured).foregroundStyle(.secondary)
                HStack {
                    Button("Tester"){m.audit()}
                    if !m.healthUSB {Button("Installer le moteur USB"){m.repair()}}
                    Button("Rechercher des mises à jour"){m.updates()}
                    Button("Licences"){m.open(engines)}
                }
                if !m.verifyText.isEmpty { Text(m.verifyText) }
                HStack {
                    Button("Exporter le diagnostic…"){m.exportReport()}
                    Button("Désinstaller…",role:.destructive){m.uninstall()}.disabled(!m.installed)
                }
            }
        }.disabled(m.active).toggleStyle(.switch)
    }
}
extension Manager {
    func updates() {
        verifyText = "Recherche en cours…"
        Task {
            do {
                let reader = Installer{_ in}
                let b = try await reader.json("https://formulae.brew.sh/api/formula/libimobiledevice.json")
                verifyText = "Version publiée • libimobiledevice \((b["versions"] as? [String:Any])?["stable"] as? String ?? "—")"
            } catch {verifyText = "Catalogues indisponibles. Vérifiez le réseau."}
        }
    }
    func exportReport() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Diagnostic-Backup.txt"
        guard panel.runModal() == .OK,let url = panel.url else {return}
        let lines = ["Apple Backup Manager 1.6",ProcessInfo.processInfo.operatingSystemVersionString,measured,"PhotoKit • \(cloudStatus)","libimobiledevice 1.4.0 • \(healthUSB)"]+store.history.prefix(50).map{"\($0.job.label) • \($0.result) • \($0.duration)"}
        do {try lines.joined(separator:"\n").write(to:url,atomically:true,encoding:.utf8)} catch {self.error = "Écriture du rapport impossible."}
    }
    func uninstall() {
        guard installed,!active,ask("Désinstaller Apple Backup Manager ?","Le lancement automatique sera désactivé. L’application et ses composants iront dans la Corbeille. Les deux sauvegardes resteront en place.","Désinstaller") else {return}
        do {
            if SMAppService.mainApp.status != .notRegistered {try SMAppService.mainApp.unregister()}
            try fm.trashItem(at:support,resultingItemURL:nil)
            try fm.trashItem(at:Bundle.main.bundleURL,resultingItemURL:nil)
            UserDefaults.standard.removePersistentDomain(forName:"fr.local.AppleBackupManager")
            NSApp.terminate(nil)
        } catch {self.error = "Désinstallation incomplète. Vérifiez les permissions dans Applications."}
    }
}

extension MainView {
    var restoration:some View {
        VStack(spacing:16) {
            Panel {
                title("Sauvegardes du Finder",p.finderEnabled ? "Préparation automatique":"Préparation manuelle","externaldrive.badge.checkmark",.indigo)
                Toggle("Préparer une copie après chaque sauvegarde iPhone",isOn:Binding(
                    get:{p.finderEnabled},set:{m.prefs.publishForFinder = $0}
                )).toggleStyle(.switch).disabled(m.active)
                Text("Chaque version est conservée séparément. Les copies datées occupent de l’espace sur le Mac. Aucune sauvegarde existante n’est remplacée.").foregroundStyle(.secondary)
                Text(finderRoot.path).font(.caption).textSelection(.enabled)
                HStack {
                    Button("Tester l’accès"){m.testFinderAccess()}
                    Button("Autoriser le dossier…"){m.testFinderAccess(choose:true)}
                    Button("Ouvrir le dossier"){m.open(finderRoot)}
                }.disabled(m.active)
                if !m.finderAccess.isEmpty {Text(m.finderAccess).font(.callout)}
            }
            Panel {
                HStack {
                    Label("Versions locales",systemImage:"clock.arrow.circlepath").font(.headline)
                    Spacer()
                    Button("Actualiser"){m.listVersions()}.disabled(m.active)
                }
                if !m.versionWarning.isEmpty {
                    Text(m.versionWarning).foregroundStyle(.orange)
                } else if m.versions.isEmpty {
                    Text("Aucune version complète détectée dans le dossier iPhone.").foregroundStyle(.secondary)
                    Button("Sauvegarde iPhone"){m.tab = .phone}
                } else {
                    Picker("Version",selection:$m.versionID) {
                        ForEach(m.versions){ v in Text(v.label).tag(v.id) }
                    }.disabled(m.active)
                    if let v = m.chosenVersion {
                        Text(v.source.path).font(.caption).textSelection(.enabled)
                        if let last = m.lastFinder {
                            Text(dateText(last.end ?? last.start)+" • "+last.result+" • "+last.detail)
                                .foregroundStyle(last.success ? Color.primary:Color.orange)
                        }
                        if v.snapshot.encrypted {
                            Text("Manifeste chiffré. La comparaison porte sur les fichiers chiffrés. Conservez le mot de passe de sauvegarde.").foregroundStyle(.secondary)
                        }
                        HStack {
                            Button("Préparer pour le Finder…"){m.prepareFinder(v)}.buttonStyle(.borderedProminent)
                            Button("Comparer les copies"){m.prepareFinder(v,verifyOnly:true)}
                            Button("Afficher la copie"){
                                let target = finderRoot.appendingPathComponent(v.archiveName)
                                if FinderBackup.directory(target) {NSWorkspace.shared.activateFileViewerSelecting([target])}
                                else {m.error = "Copie absente ou inaccessible."}
                            }
                        }.disabled(m.active)
                    }
                }
            }
            Panel {
                Label("Confirmer dans le Finder",systemImage:"checklist").font(.headline)
                Text("Branchez et déverrouillez l’iPhone. Dans le Finder, sélectionnez-le, puis ouvrez Général → Gérer les sauvegardes. Vérifiez la date et utilisez « Afficher dans le Finder » pour identifier la bonne copie.")
                Text("La présence dans cette liste ne garantit pas la restauration. Gardez une autre sauvegarde fiable. Aucun bouton de cette page n’efface l’iPhone.").foregroundStyle(.secondary)
                Button("Ouvrir le Finder"){m.open(home)}
            }
        }.onAppear {m.listVersions()}.onChange(of:m.active) {_,active in if !active {m.listVersions()} }
    }
}

struct LiveProgress:View {
    let job:Job
    let start:Date
    let meter:Meter
    let sample:TransferSample?
    let phase:String

    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text(phase)
                Spacer()
                TimelineView(.periodic(from:start,by:1)) { c in
                    Text(elapsedText(c.date.timeIntervalSince(start))).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if job == .backup,!meter.success,let sample {
                HStack(spacing:18) {
                    metric("Reçus sur le Mac",sizeText(sample.bytes))
                    Divider()
                    metric("Fichiers reçus",sample.files.formatted(.number.locale(Locale(identifier:"fr_FR"))))
                    Divider()
                    metric("Débit récent",sample.rate.map{sizeText($0)+"/s"} ?? "Calcul…")
                }.frame(height:54)
            }
            if let value = meter.displayedPercent {
                HStack {
                    Text(job == .backup ? meter.progressLabel : job == .finder ? "Lecture de cette copie" : "Éléments traités").fontWeight(.medium)
                    if meter.isBatch {Text(meter.batchVolume).foregroundStyle(.secondary)}
                    Spacer()
                    Text("\(Int(value)) %").fontWeight(.semibold).monospacedDigit()
                }
                ProgressView(value:value,total:100).progressViewStyle(.linear)
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            if job == .backup, !meter.success, meter.percent == nil {
                if meter.isBatch {
                    Text("Chaque lot a sa propre barre. iOS ne précise pas le nombre de lots restants.").font(.callout).foregroundStyle(.secondary)
                } else if sample != nil || meter.phase == "Réception des fichiers" {
                    Text("iOS n’a pas communiqué le volume total de la sauvegarde.").font(.callout).foregroundStyle(.secondary)
                }
            }
            if job != .backup || sample == nil || meter.success {
                HStack {
                    if let n = meter.files {Text("\(n) fichiers")}
                    if meter.bytes > 0 {Text(sizeText(meter.bytes)+(job == .finder ? " lus":" transférés"))}
                    if job != .finder && meter.bytes > 0 {
                        let seconds = max(1,Date().timeIntervalSince(start))
                        Text("≈ "+sizeText(Int64(Double(meter.bytes)/seconds))+"/s")
                    }
                    if let v = meter.percent,v > 1,v < 100,job == .backup {
                        Text("≈ "+elapsedText(Date().timeIntervalSince(start)*(100-v)/v)+" restantes")
                    }
                }.font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    func metric(_ title:String,_ text:String)->some View {
        VStack(alignment:.leading,spacing:4) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(text).font(.system(size:20,weight:.semibold,design:.rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}
