import Foundation
import Darwin

// Only measure the incoming Snapshot. An incremental job begins with a clone
// of the previous backup whose size must never be treated as new traffic.
struct TransferSample: Equatable, Sendable {
    var bytes: Int64 = 0
    var files = 0
    var rate: Int64?
    var time: TimeInterval = 0

    static func read(_ root:URL) -> TransferSample? {
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {return nil}
        var sample = TransferSample()
        guard sample.walk(fd) else {return nil}
        sample.time = ProcessInfo.processInfo.systemUptime
        return sample
    }

    private mutating func walk(_ fd:Int32) -> Bool {
        guard let dir = fdopendir(fd) else {close(fd);return false}
        defer {closedir(dir)}
        while !Task.isCancelled {
            errno = 0
            guard let item = readdir(dir) else {return errno == 0}
            let ok = withUnsafePointer(to:&item.pointee.d_name) {
                $0.withMemoryRebound(to:CChar.self,capacity:Int(MAXPATHLEN)) { name in
                    if name[0] == 46 && (name[1] == 0 || (name[1] == 46 && name[2] == 0)) {return true}
                    var st = stat()
                    guard fstatat(fd,name,&st,AT_SYMLINK_NOFOLLOW) == 0 else {return false}
                    switch st.st_mode & S_IFMT {
                    case S_IFREG:
                        bytes += st.st_size
                        files += 1
                        return true
                    case S_IFDIR:
                        let sub = openat(fd,name,O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                        return sub >= 0 && walk(sub)
                    default: return false
                    }
                }
            }
            if !ok {return false}
        }
        return false
    }

    func relative(to previous:TransferSample?) -> TransferSample {
        var current = self
        if let previous, time > previous.time, bytes >= previous.bytes {
            current.rate = Int64(Double(bytes-previous.bytes)/(time-previous.time))
        }
        return current
    }

    static func monitor(_ candidate:URL, report:@escaping @Sendable(TransferSample)->Void) -> Task<Void,Never> {
        Task.detached(priority:.background) {
            let incoming = candidate.appendingPathComponent("Snapshot",isDirectory:true)
            var previous:TransferSample?
            while !Task.isCancelled {
                let start = ProcessInfo.processInfo.systemUptime
                if let sample = read(incoming),sample.files > 0,!Task.isCancelled {
                    report(sample.relative(to:previous))
                    previous = sample
                }
                // Bound the cost of polling on slower disks and very large trees.
                let elapsed = ProcessInfo.processInfo.systemUptime-start
                do {try await Task.sleep(for:.seconds(max(4,elapsed*12)))} catch {return}
            }
        }
    }
}

func elapsedText(_ seconds:TimeInterval)->String {
    let n = max(0,Int(seconds))
    if n < 60 {return "\(n) s"}
    if n < 3600 {return String(format:"%d min %02d s",n/60,n%60)}
    return String(format:"%d h %02d min %02d s",n/3600,(n/60)%60,n%60)
}
