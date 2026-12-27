import Foundation

class HelperDelegate: NSObject, NSXPCListenerDelegate {
    func listener(
        _ listener: NSXPCListener,
        shouldAcceptNewConnection newConnection: NSXPCConnection
    ) -> Bool {
        NSLog("HelperDelegate: incoming XPC connection from pid %d", newConnection.processIdentifier)

        newConnection.exportedInterface = NSXPCInterface(with: HelperProtocol.self)
        let service = HelperService()
        newConnection.exportedObject = service
        // Also when the app crashes
        newConnection.invalidationHandler = { service.appLeft() }
        newConnection.resume()

        NSLog("HelperDelegate: accepted connection")
        return true
    }
}
