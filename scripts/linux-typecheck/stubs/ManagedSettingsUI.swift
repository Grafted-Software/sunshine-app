@_exported import Foundation
import ManagedSettings
import UIKit
public struct ShieldConfiguration {
    public struct Label {
        public init(text: String, color: UIColor) {}
    }
    public init(backgroundBlurStyle: UIBlurEffect.Style? = nil, backgroundColor: UIColor? = nil, icon: UIImage? = nil,
                title: Label? = nil, subtitle: Label? = nil, primaryButtonLabel: Label? = nil,
                primaryButtonBackgroundColor: UIColor? = nil, secondaryButtonLabel: Label? = nil) {}
}
open class ShieldConfigurationDataSource: NSObject {
    open func configuration(shielding application: Application) -> ShieldConfiguration { ShieldConfiguration() }
    open func configuration(shielding application: Application, in category: ActivityCategory) -> ShieldConfiguration {
        ShieldConfiguration()
    }
    open func configuration(shielding webDomain: WebDomain) -> ShieldConfiguration { ShieldConfiguration() }
    open func configuration(shielding webDomain: WebDomain, in category: ActivityCategory) -> ShieldConfiguration {
        ShieldConfiguration()
    }
}
