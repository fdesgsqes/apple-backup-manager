import Foundation
import Darwin
@main struct Proof {
 static func main() async throws {
    let dir = URL(fileURLWithPath:fm.currentDirectoryPath).appendingPathComponent(".build/hashing-"+UUID().uuidString)
    try privateFolder(dir)
    defer {try? fm.removeItem(at:dir)}
    let sample = dir.appendingPathComponent("synthetic")
    _ = fm.createFile(atPath:sample.path,contents:nil)
    let fd = try FileHandle(forWritingTo:sample)
    try fd.truncate(atOffset:2_147_483_650)
    try fd.close()
    let task = Task.detached {
        _ = try FinderBackup.digest(dir) {_,_ in }
    }
    try await task.value
    var u = rusage()
    getrusage(RUSAGE_SELF,&u)
    print("Maximum résident pour 2 Gio synthétiques",u.ru_maxrss)
    precondition(u.ru_maxrss > 0 && u.ru_maxrss < 192*1024*1024)
    print("OK calcul SHA-256 de 2 Gio avec moins de 192 Mio résidents")
 }
}
