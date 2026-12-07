//
//  HostedBinder.swift
//  Binder
//

import Dispatch
import Synchronization
import CBinder

/// Where ``IBinder`` meets the driver.
///
/// Generated interfaces speak ``IBinder``: an async `transact` on any object,
/// local or remote. The driver speaks handles, node ids and reference counts.
/// This is the translation between them, in both directions:
///
/// - an ``IBinder`` this process implements is hosted as a ``LocalObject``
///   whose handler delivers each call to it;
/// - binder objects written with ``Parcel/appendStrongBinder(_:)`` are given
///   their wire form when a parcel is sent;
/// - binder objects arriving in a parcel are turned back into owned
///   references — a ``RemoteProxy`` for an object elsewhere, the
///   implementation itself for one hosted here — and attached to the parcel,
///   so ``Parcel/Reader/readStrongBinder()`` can return them.
public extension BinderConnection {

    /// Host an interface implementation so other processes can call it.
    ///
    /// Sending `binder` in a parcel over this connection does this
    /// implicitly; call it directly to publish the object, with
    /// ``addService(named:object:allowIsolated:dumpPriority:header:)``.
    /// Asking again for the same implementation returns the same object.
    ///
    /// Each call is delivered to `binder` with ``BinderCaller/current`` set to
    /// the caller the driver reports. The serving thread waits while the call
    /// runs, so serve on as many threads as calls are expected to overlap.
    ///
    /// The object stays hosted until it is withdrawn with ``withdraw(_:)``,
    /// whether or not anything still refers to it.
    func makeLocalObject(for binder: any IBinder) -> LocalObject {
        let descriptor = (binder as? BinderStub)?.interfaceDescriptor ?? ""
        return localObjects.register(
            binder: binder,
            interfaceDescriptor: descriptor,
            handler: handler(for: binder)
        )
    }
}

// MARK: - Delivering calls

internal extension BinderConnection {

    /// The handler that delivers driver transactions to an implementation.
    ///
    /// Holds the connection weakly: the connection's registry holds the
    /// handler, and a strong reference back would keep both alive forever.
    func handler(for binder: any IBinder) -> LocalObject.Handler {
        { [weak self] transaction throws(BinderError) -> Parcel? in
            guard let self else {
                throw BinderError.deadObject
            }
            let request = try self.attachObjects(toIncoming: transaction.request)
            return try Self.deliver(transaction, request: request, to: binder)
        }
    }

    /// Run an async call to completion on the calling thread.
    ///
    /// A ``LocalObject/Handler`` is synchronous — it runs on a serving thread,
    /// which has to answer the driver before it takes the next command — and an
    /// ``IBinder`` is not. The serving thread is not one of the cooperative
    /// pool's, so blocking it costs nothing the pool needs.
    static func deliver(
        _ transaction: LocalObject.Transaction,
        request: Parcel,
        to binder: any IBinder
    ) throws(BinderError) -> Parcel? {
        let caller = BinderCaller(
            processID: transaction.senderProcessID,
            userID: transaction.senderUserID
        )
        let code = transaction.code
        let flags = transaction.flags
        let outcome = Outcome()
        let finished = DispatchSemaphore(value: 0)

        Task {
            let result: Result<Parcel, any Error>
            do {
                result = .success(try await BinderCaller.$current.withValue(caller) {
                    try await binder.transact(code: code, data: request, flags: flags)
                })
            } catch {
                result = .failure(error)
            }
            outcome.result.withLock { $0 = result }
            finished.signal()
        }
        finished.wait()

        switch outcome.result.withLock({ $0 }) {
        case .success(let reply)?:
            return reply
        case .failure(let error as BinderError)?:
            throw error
        case .failure(let error as ParcelError)?:
            throw BinderError.parcel(error)
        case .failure?, nil:
            throw BinderError.failedTransaction
        }
    }

    private final class Outcome: Sendable {
        let result = Mutex<Result<Parcel, any Error>?>(nil)
    }
}

// MARK: - Objects in parcels

internal extension BinderConnection {

    /// Give each attached binder object its wire form for this connection.
    ///
    /// A ``RemoteProxy`` already carries its handle, but only this connection's
    /// handles mean anything here, so one from another connection is refused
    /// rather than sent as a number addressing something else. Any other
    /// binder is hosted — or found, if it already is — and written as its node.
    func flatten(_ parcel: Parcel) throws(BinderError) -> Parcel {
        guard !parcel.binders.isEmpty else {
            return parcel
        }
        var flattened = parcel
        for (offset, binder) in parcel.binders.sorted {
            var object = flat_binder_object()
            if let proxy = binder as? RemoteProxy {
                guard proxy.connection === self else {
                    throw BinderError.foreignObject
                }
                object.hdr = binder_object_header(type: .handle)
                object.handle = proxy.handle
            } else {
                let local = makeLocalObject(for: binder)
                object.hdr = binder_object_header(type: .binder)
                object.flags = FlatBinderObjectFlags.acceptsFDs.rawValue
                object.binder = binder_uintptr_t(local.id)
                object.cookie = binder_uintptr_t(local.id)
            }
            flattened.overwrite(bitPattern: object, at: offset)
        }
        return flattened
    }

    /// Attach the objects in a reply, adopting the reference the connection
    /// took for each handle before the reply's buffer went back.
    ///
    /// Every handle is adopted whether or not anything reads it, so that the
    /// parcel releases the references it is not asked for.
    func attachObjects(toReply reply: Parcel) -> Parcel {
        attachObjects(to: reply) { object in adopt(object) }
    }

    /// Attach the objects in an incoming request.
    ///
    /// Unlike a reply's, these hold no reference of ours: the driver's
    /// reference belongs to the transaction buffer, which goes back when the
    /// call is answered. So each handle is acquired now, while the buffer still
    /// keeps it valid.
    func attachObjects(toIncoming request: Parcel) throws(BinderError) -> Parcel {
        var failure: BinderError?
        let attached = attachObjects(to: request) { object in
            guard failure == nil else { return nil }
            do throws(BinderError) {
                return try retain(object)
            } catch {
                failure = error
                return nil
            }
        }
        if let failure {
            throw failure
        }
        return attached
    }

    private func attachObjects(
        to parcel: Parcel,
        proxy: (RemoteObject) -> RemoteProxy?
    ) -> Parcel {
        var attached = parcel
        let size = MemoryLayout<flat_binder_object>.size
        for offset in parcel.objectOffsets where offset >= 0 && offset + size <= parcel.bytes.count {
            let object = Array(parcel.bytes[offset ..< offset + size])
                .withUnsafeBytes { $0.loadUnaligned(as: flat_binder_object.self) }
            switch BinderType(rawValue: object.hdr.type) {
            case .handle?, .weakHandle?:
                attached.binders[offset] = proxy(RemoteObject(handle: object.handle))
            case .binder?, .weakBinder?:
                // One of ours, come back: the driver hands back the id it was
                // registered with.
                attached.binders[offset] = localObjects.object(for: UInt64(object.binder))?.binder
            default:
                continue
            }
        }
        return attached
    }
}
