//
//  BinderCaller.swift
//  Binder
//

/// The process that made the call an ``IBinder`` is handling.
///
/// The driver fills these in on every incoming transaction, so unlike anything
/// in the request they cannot be forged by the caller, and they are what a
/// service should check permissions against. AIDL's `@EnforcePermission` is
/// not checked by generated Swift stubs; an implementation checks
/// ``current`` itself.
///
/// ```swift
/// override func shutdown() async throws {
///     guard BinderCaller.current?.userID == 1000 else {   // system only
///         throw BinderError.failedTransaction
///     }
///     ...
/// }
/// ```
public struct BinderCaller: Equatable, Hashable, Sendable {

    /// The calling process, as the driver reports it.
    public let processID: Int32

    /// The calling process's effective uid, as the driver reports it.
    public let userID: UInt32

    public init(processID: Int32, userID: UInt32) {
        self.processID = processID
        self.userID = userID
    }
}

public extension BinderCaller {

    /// The caller of the transaction the current task is handling.
    ///
    /// Set for the duration of a call delivered by the driver to an object
    /// hosted with ``BinderConnection/makeLocalObject(for:)``, and inherited
    /// by child tasks. `nil` when the object was called directly in this
    /// process, which involves no driver and so no caller it could vouch for.
    @TaskLocal static var current: BinderCaller?
}
