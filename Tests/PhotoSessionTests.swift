import Foundation

private final class FakePhotos: @unchecked Sendable {
    private let lock = NSLock()
    private var callbacks = [(PhotoRequest<Void>, @Sendable (Data) -> Void)]()
    private var cancelled = 0
    var count: Int { lock.withLock { callbacks.count } }
    var cancellations: Int { lock.withLock { cancelled } }
    func start(_ request:PhotoRequest<Void>, _ receive:@escaping @Sendable (Data)->Void) {
        receive(Data([10,20]))
        lock.withLock { callbacks.append((request,receive)) }
    }
    func register(_ i:Int) {
        let request = lock.withLock {callbacks[i].0}
        request.registerCancel { [weak self] in self?.didCancel() }
    }
    private func didCancel() {lock.withLock {cancelled += 1}}
    func finish(_ i:Int) {
        let (request,write) = lock.withLock {callbacks[i]}
        write(Data([30]))
        request.complete(.success(()))
        request.complete(.failure(Failure("Réponse tardive")))
    }
}

@main struct PhotoSessionTests {
    static func check(_ ok:Bool,_ what:String) {precondition(ok,what); print("OK",what)}
    static func eventually(_ condition:()->Bool) async throws {
        for _ in 0..<400 {
            if condition() {return}
            try await Task.sleep(for:.milliseconds(5))
        }
        fatalError("Délai dépassé")
    }
    static func main() async throws {
        let root = URL(fileURLWithPath:fm.currentDirectoryPath).appendingPathComponent(".build/Veille-"+UUID().uuidString)
        try privateFolder(root)
        defer {try? fm.removeItem(at:root)}
        let output = PhotoOutput(path:root.appendingPathComponent("copie.jpg"),date:nil)
        func partials() throws ->Int {try fm.contentsOfDirectory(atPath:root.path).filter{$0.hasSuffix(".part")}.count}
        func copy(_ source:FakePhotos,_ session:PhotoSession)->Task<Void,Error> {
            Task.detached {
                try await session.perform { request in
                    _ = try await PhotoStream().download({ source.start($0,$1) },request:request,to:output,progress:{_ in})
                }
            }
        }
        let never = FakePhotos(), stopped = copy(never,PhotoSession())
        try await eventually {never.count == 1}
        check(try partials() == 1,"écriture temporaire avant interruption")
        let start = ContinuousClock.now
        stopped.cancel()
        do {try await stopped.value;fatalError()} catch is CancellationError {}
        check(start.duration(to:.now) < .seconds(2),"arrêt sans réponse de Photos en moins de deux secondes")
        never.register(0)
        try await eventually {never.cancellations == 1}
        never.finish(0)
        check(try partials() == 0 && !output.exists(),"identifiant tardif annulé et données tardives ignorées")

        let sleep = PhotoSession(), source = FakePhotos(), active = copy(source,sleep)
        try await eventually {source.count == 1}
        source.register(0)
        sleep.pause()
        sleep.pause()
        try await eventually {source.cancellations == 1 && (try? partials()) == 0}
        try await Task.sleep(for:.milliseconds(250))
        check(try source.count == 1 && !output.exists(),"veille répétée sans reprise prématurée ni publication partielle")
        sleep.resume()
        sleep.resume()
        try await eventually {source.count == 2}
        source.finish(0)
        source.finish(1)
        try await active.value
        check(try Data(contentsOf:output.path) == Data([10,20,30]) && partials() == 0 && source.count == 2,"réveil avec reprise unique du fichier interrompu")
        let pending = PhotoSession(), second = FakePhotos(), userStop = copy(second,pending)
        try await eventually {second.count == 1}
        pending.pause()
        try await eventually {(try? partials()) == 0}
        userStop.cancel()
        pending.resume()
        do {try await userStop.value;fatalError()} catch is CancellationError {}
        check(try second.count == 1 && Data(contentsOf:output.path) == Data([10,20,30]),"arrêt pendant la pause prioritaire sur le réveil, copie précédente intacte")

        let timeout = PhotoRequest<Void>(timeout:0.15)
        do {
            _ = try await PhotoStream().download({_,write in write(Data([1]))},request:timeout,to:output,progress:{_ in})
            fatalError()
        } catch let error as Failure {
            check(try error.message.contains("répond") && partials() == 0,"absence de réponse détectée et fichier temporaire retiré")
        }
        let slow = PhotoRequest<Int>(timeout:0.5)
        let result = try await slow.wait {
            for i in 1...4 {
                Thread.sleep(forTimeInterval:0.18)
                slow.progress(Double(i)/4)
            }
            slow.complete(.success(12))
        }
        check(result == 12,"téléchargement lent maintenu tant que la progression avance")
        let io = PhotoRequest<Void>()
        do {
            try await io.wait {io.receive {throw Failure("disque")}; io.complete(.success(()))}
            fatalError()
        } catch let error as Failure {check(error.message == "disque","erreur disque conservée même après une réponse de succès")}
        let pre = PhotoRequest<Void>()
        let cancelled = Task.detached {
            withUnsafeCurrentTask {$0?.cancel()}
            try await pre.wait {fatalError("appel inattendu")}
        }
        do {try await cancelled.value;fatalError()} catch is CancellationError {print("OK arrêt avant envoi de la demande")}
        for _ in 0..<100 {
            let req = PhotoRequest<Int>()
            let racer = Task.detached {try await req.wait { req.complete(.success(1));req.complete(.success(2)) }}
            racer.cancel()
            do {let n = try await racer.value;precondition(n == 1)} catch is CancellationError {}
        }
        print("OK 100 courses entre arrêt et réponse sans double reprise")
        var p = Preferences()
        p.photoSchedule = PhotoSchedule(frequency:.weekly)
        let now = Date()
        p.deferPhotosAfterStop(now:now)
        check(p.nextTry == p.photoSchedule?.next(after:now) && p.nextTry > now && p.failures == 0 && !p.approvedCloud,"arrêt manuel sans échec, automatisation différée et autorisation inchangée")
    }
}
