@_exported import Foundation
public let SFExtensionMessageKey: String = "message"
public protocol NSExtensionRequestHandling: NSObjectProtocol {
    func beginRequest(with context: NSExtensionContext)
}
open class NSExtensionContext: NSObject {
    open var inputItems: [Any] { [] }
    open func completeRequest(returningItems items: [Any]?, completionHandler: ((Bool) -> Void)? = nil) {}
}
open class NSExtensionItem: NSObject {
    open var userInfo: [AnyHashable: Any]?
}
