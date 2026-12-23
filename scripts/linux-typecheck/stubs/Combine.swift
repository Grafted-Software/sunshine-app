@_exported import Foundation
// What `AppBlocker` uses to follow Screen Time's authorisation. A sink never fires here.
public final class AnyCancellable {
    public init() {}
    public func cancel() {}
}
public protocol ObservableObject: AnyObject {}
@propertyWrapper public struct Published<Value> {
    public struct Publisher {
        public func sink(receiveValue: @escaping (Value) -> Void) -> AnyCancellable { AnyCancellable() }
    }
    public var wrappedValue: Value
    public var projectedValue: Publisher { Publisher() }
    public init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}
