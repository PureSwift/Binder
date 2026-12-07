//
//  StrongBinder.swift
//  Binder
//

import CBinder

/// Binder objects as AIDL passes them: any ``IBinder``, or null.
///
/// libbinder's `writeStrongBinder` writes a `flat_binder_object` followed by an
/// `int32` stability level (see ``BinderStability``). What goes in the object
/// depends on where the binder lives:
///
/// - a ``RemoteProxy`` is written as `BINDER_TYPE_HANDLE` with its handle;
/// - anything else is an object this process hosts, written as
///   `BINDER_TYPE_BINDER`. Its node id does not exist until a connection
///   registers it, so the object is written as a placeholder and the
///   connection fills it in when it sends the parcel;
/// - null is a `BINDER_TYPE_BINDER` of all zeroes, with no object offset and
///   ``BinderStability/undeclared`` stability.
///
/// The binder itself is attached to the parcel too. That is how a parcel
/// handed directly to an object in this process — with no driver in between —
/// reads back the very instance that was written, and how a connection finds
/// the objects it has to register or translate.
public extension Parcel {

    /// Append a strong binder, or a null binder.
    ///
    /// The `writeStrongBinder` of AIDL's `IBinder` and interface parameters.
    mutating func appendStrongBinder(_ binder: (any IBinder)?) {
        var object = flat_binder_object()
        guard let binder else {
            object.hdr = binder_object_header(type: .binder)
            append(bitPattern: object)
            append(Int32(BinderStability.undeclared.rawValue))
            return
        }

        let stability: BinderStability
        if let proxy = binder as? RemoteProxy {
            object.hdr = binder_object_header(type: .handle)
            object.handle = proxy.handle
            stability = proxy.stability
        } else {
            object.hdr = binder_object_header(type: .binder)
            object.flags = FlatBinderObjectFlags.acceptsFDs.rawValue
            stability = .local
        }

        binders[count] = binder
        recordObjectOffset()
        append(bitPattern: object)
        append(Int32(stability.rawValue))
    }
}

public extension Parcel.Reader {

    /// Read a strong binder written by ``Parcel/appendStrongBinder(_:)`` or by
    /// libbinder's `writeStrongBinder`.
    ///
    /// - Returns: the binder, or `nil` for a null binder. A binder that lives
    ///   in another process comes back as a ``RemoteProxy`` owning its own
    ///   reference; one this process hosts comes back as the object itself.
    ///
    /// - Throws: ``ParcelError/unresolvedBinder`` if the parcel carries an
    ///   object it was not given ownership of. Parcels received through an
    ///   ``IBinder`` — a ``RemoteProxy`` reply, or a request delivered to an
    ///   object hosted with ``BinderConnection/makeLocalObject(for:)`` — have
    ///   every object attached.
    mutating func readStrongBinder() throws(ParcelError) -> (any IBinder)? {
        let start = offset
        let object = try read(bitPattern: flat_binder_object.self)
        let stability = try readInt32()

        if let binder = binders[start] {
            if let proxy = binder as? RemoteProxy,
               let level = BinderStability(rawValue: Int16(truncatingIfNeeded: stability)) {
                proxy.recordStability(level)
            }
            return binder
        }
        if object.hdr.type == BinderType.binder.rawValue, object.binder == 0, object.cookie == 0 {
            return nil
        }
        throw ParcelError.unresolvedBinder
    }
}

// MARK: - Attached objects

/// The binder objects attached to a parcel, by the offset of each one's
/// `flat_binder_object`.
///
/// Compared and hashed by object identity, since an ``IBinder`` is a reference
/// to an endpoint rather than a value.
internal struct BinderTable: Hashable, Sendable {

    private var entries: [Int: any IBinder] = [:]

    init() { }

    subscript(offset: Int) -> (any IBinder)? {
        get { entries[offset] }
        set { entries[offset] = newValue }
    }

    var isEmpty: Bool {
        entries.isEmpty
    }

    /// The attached objects in wire order.
    var sorted: [(offset: Int, binder: any IBinder)] {
        entries.sorted { $0.key < $1.key }.map { (offset: $0.key, binder: $0.value) }
    }

    static func == (lhs: BinderTable, rhs: BinderTable) -> Bool {
        lhs.entries.count == rhs.entries.count && lhs.entries.allSatisfy { offset, binder in
            rhs.entries[offset].map { $0 === binder } ?? false
        }
    }

    func hash(into hasher: inout Hasher) {
        for (offset, binder) in sorted {
            hasher.combine(offset)
            hasher.combine(ObjectIdentifier(binder))
        }
    }
}
