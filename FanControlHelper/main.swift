import Foundation

let listener = NSXPCListener(machServiceName: kHelperMachServiceName)
#if !DEBUG
// macOS turns everybody else away before the delegate hears of them. Debug builds have no team to check.
listener.setConnectionCodeSigningRequirement(XPCSecurity.clientRequirement)
#endif
let delegate = HelperDelegate()
listener.delegate = delegate

HelperService.lookAfterFans()
HelperService.watchForSleep()
listener.resume()

// Give the fans back on termination
let signalSources = [SIGTERM, SIGINT].map { number in
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
    source.setEventHandler {
        HelperService.cleanupOnExit()
        exit(0)
    }
    source.activate()
    return source
}

RunLoop.current.run()
