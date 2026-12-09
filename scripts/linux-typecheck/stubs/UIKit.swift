@_exported import CoreGraphics

// What the lifted screen-share members use (Apple's signatures; bodies do nothing).
open class UIApplication {
    public enum State: Int {
        case active, inactive, background
    }
    open class var shared: UIApplication { UIApplication() }
    open var applicationState: UIApplication.State { .active }
    open var isProtectedDataAvailable: Bool { true }
}
