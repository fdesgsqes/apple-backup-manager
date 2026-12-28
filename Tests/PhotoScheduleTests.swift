import Foundation

@main struct PhotoScheduleTests {
    static func check(_ ok:Bool,_ what:String) {precondition(ok,what);print("OK",what)}
    static func main() throws {
        let zone = TimeZone(identifier:"Europe/Paris")!
        let formatter = ISO8601DateFormatter()
        func date(_ iso:String)->Date {formatter.date(from:iso)!}
        var plan = PhotoSchedule()
        func test(_ before:String,_ after:String,_ title:String) {
            check(plan.next(after:date(before),zone:zone) == date(after),title)
        }
        check(PhotoFrequency.allCases.map(\.label) == ["Tous les jours","Toutes les semaines","Tous les mois"],"trois fréquences photo")
        test("2026-12-16T19:02:25+01:00","2026-12-17T19:00:00+01:00","fréquence quotidienne après une copie manuelle")
        test("2026-12-17T18:59:59+01:00","2026-12-17T19:00:00+01:00","heure quotidienne avant échéance")
        plan.hour = 0
        test("2026-12-31T23:59:59+01:00","2027-01-01T00:00:00+01:00","minuit et passage à la nouvelle année")
        plan.hour = 2; plan.minute = 30
        test("2026-03-28T15:00:00+01:00","2026-03-29T03:00:00+02:00","heure absente au printemps, premier instant disponible")
        test("2026-10-25T00:00:00+02:00","2026-10-25T02:30:00+02:00","première occurrence à l’heure d’hiver")
        test("2026-10-25T02:30:00+02:00","2026-10-26T02:30:00+01:00","aucun doublon à l’heure d’hiver")
        plan = PhotoSchedule(frequency:.weekly,hour:8,minute:15,weekday:2)
        test("2026-12-16T19:02:25+01:00","2026-12-21T08:15:00+01:00","prochain lundi matin")
        test("2026-12-21T08:15:00+01:00","2026-12-28T08:15:00+01:00","une fois par semaine")
        plan.weekday = 1
        test("2026-03-22T08:16:00+01:00","2026-03-29T08:15:00+02:00","dimanche et changement de fuseau horaire saisonnier")
        plan = PhotoSchedule(frequency:.monthly,monthDay:31)
        test("2027-01-31T19:01:00+01:00","2027-02-28T19:00:00+01:00","février non bissextile")
        test("2028-01-31T19:01:00+01:00","2028-02-29T19:00:00+01:00","février bissextile")
        test("2027-02-28T19:01:00+01:00","2027-03-31T19:00:00+02:00","retour au 31 après février")
        test("2026-12-31T19:00:00+01:00","2027-01-31T19:00:00+01:00","mensuel sur deux années")
        plan.monthDay = 32
        check(plan.next(after:Date(),zone:zone)==nil,"jour invalide sans lancement")
        var p = Preferences()
        let old = date("2026-11-02T18:00:00+01:00")
        let change = date("2026-12-16T19:05:00+01:00")
        p.setPhotoSchedule(PhotoSchedule(),now:change)
        check(p.nextPhotoDate(lastSuccess:old,zone:zone)==nil,"nouvelle fréquence sans autorisation implicite")
        p.approvedCloud = true
        check(p.nextPhotoDate(lastSuccess:nil,zone:zone)==nil,"aucune première copie automatique")
        let due = date("2026-12-17T19:00:00+01:00")
        check(p.nextPhotoDate(lastSuccess:old,zone:zone)==due,"modification sans lancement rétroactif")
        let wake = date("2026-12-20T20:00:00+01:00")
        check(p.nextPhotoDate(lastSuccess:old,zone:zone)! < wake && p.nextPhotoDate(lastSuccess:wake,zone:zone) == date("2026-12-21T19:00:00+01:00"),"un rattrapage après plusieurs jours de veille")
        p.autoCloud = false
        check(p.nextPhotoDate(lastSuccess:old,zone:zone)==nil,"pas de rattrapage si l’automatisation est désactivée")
        var archive = Archive()
        archive.prefs.photoSchedule = nil
        archive.prefs.minutes = 120
        archive.prefs.approvedCloud = true
        archive.history = [Entry(start:old,end:old,job:.sync,path:archive.prefs.photos,result:"Réussite")]
        let file = URL(fileURLWithPath:fm.currentDirectoryPath).appendingPathComponent(".build/plan-"+UUID().uuidString+".json")
        defer {try? fm.removeItem(at:file)}
        try archive.save(to:file)
        var upgraded = try Archive.load(file)
        check(upgraded.prefs.photoSchedule?.frequency == .daily && upgraded.prefs.approvedCloud && upgraded.history.first?.end == old,"migration des deux heures sans perte d’autorisation ni historique")
        upgraded.prefs.setPhotoSchedule(PhotoSchedule(frequency:.weekly,hour:9,minute:35,weekday:6),now:change)
        try upgraded.save(to:file)
        let restored = try Archive.load(file)
        check(restored.prefs.photoSchedule == upgraded.prefs.photoSchedule && restored.prefs.nextPhotoDate(lastSuccess:old,zone:zone) == date("2026-12-18T09:35:00+01:00"),"fréquence, jour et heure conservés à la relance")
    }
}
