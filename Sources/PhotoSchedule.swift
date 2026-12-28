import Foundation

enum PhotoFrequency:String, Codable, CaseIterable {
    case daily, weekly, monthly
    var label:String {
        switch self {
        case .daily: return "Tous les jours"
        case .weekly: return "Toutes les semaines"
        case .monthly: return "Tous les mois"
        }
    }
}

struct PhotoSchedule:Codable,Equatable {
    var frequency:PhotoFrequency = .daily
    var hour = 19, minute = 0
    var weekday = 2, monthDay = 1
    var changedAt = Date()
    static let weekdays = [2,3,4,5,6,7,1]
    static func dayName(_ day:Int)->String {
        let names = ["Dimanche","Lundi","Mardi","Mercredi","Jeudi","Vendredi","Samedi"]
        return (1...7).contains(day) ? names[day-1] : "—"
    }
    var description:String {
        let time = String(format:"%02d h %02d",hour,minute)
        switch frequency {
        case .daily: return "Tous les jours à "+time
        case .weekly: return "Chaque "+Self.dayName(weekday).lowercased()+" à "+time
        case .monthly: return "Le \(monthDay == 1 ? "1er" : String(monthDay)) de chaque mois à "+time
        }
    }

    // Compute a wall-clock appointment, never a fixed number of seconds.
    // Always use the chosen day again after a short month.
    func next(after date:Date, zone:TimeZone = .current)->Date? {
        guard (0...23).contains(hour),(0...59).contains(minute),
              (1...7).contains(weekday),(1...31).contains(monthDay) else {return nil}
        var cal = Calendar(identifier:.gregorian)
        cal.timeZone = zone
        let today = cal.startOfDay(for:date)
        for offset in 0...1 {
            let day:Date?
            switch frequency {
            case .daily:
                day = cal.date(byAdding:.day,value:offset,to:today)
            case .weekly:
                let delta = (weekday - cal.component(.weekday,from:today) + 7) % 7
                day = cal.date(byAdding:.day,value:delta + offset*7,to:today)
            case .monthly:
                guard let first = cal.dateInterval(of:.month,for:today)?.start,
                      let month = cal.date(byAdding:.month,value:offset,to:first),
                      let days = cal.range(of:.day,in:.month,for:month)?.count else {return nil}
                day = cal.date(byAdding:.day,value:min(monthDay,days)-1,to:month)
            }
            guard let day,let occurrence = cal.date(bySettingHour:hour,minute:minute,second:0,of:day,
                matchingPolicy:.nextTime,repeatedTimePolicy:.first,direction:.forward) else {return nil}
            if occurrence > date {return occurrence}
        }
        return nil
    }
}

extension Preferences {
    mutating func setPhotoSchedule(_ value:PhotoSchedule,now:Date = Date()) {
        var plan = value
        plan.changedAt = now
        photoSchedule = plan
        nextTry = .distantPast
        failures = 0
    }
    func nextPhotoDate(lastSuccess:Date?,zone:TimeZone = .current)->Date? {
        guard autoCloud,approvedCloud,let lastSuccess,let plan = photoSchedule,
              let next = plan.next(after:max(lastSuccess,plan.changedAt),zone:zone) else {return nil}
        return max(next,nextTry)
    }
    mutating func deferPhotosAfterStop(now:Date) {
        nextTry = photoSchedule?.next(after:now) ?? .distantFuture
    }
}
