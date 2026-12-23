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

// The block screen (ShieldConfig).
public enum UIUserInterfaceStyle: Int { case unspecified, light, dark }
public final class UITraitCollection: NSObject {
    public var userInterfaceStyle: UIUserInterfaceStyle { .light }
}
open class UIColor: NSObject {
    public init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {}
    public init(dynamicProvider: @escaping (UITraitCollection) -> UIColor) {}
}
open class UIImage: NSObject {
    public enum RenderingMode: Int { case automatic, alwaysOriginal, alwaysTemplate }
    public init?(systemName: String) {}
    open func withTintColor(_ color: UIColor, renderingMode: RenderingMode) -> UIImage { self }
}
open class UIBlurEffect: NSObject {
    public enum Style: Int { case extraLight, light, dark, regular, prominent }
}
