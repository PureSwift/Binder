//
//  BinderPartition.swift
//  Binder
//

import Synchronization

/// The Android partition this process belongs to, which decides two values
/// libbinder fixes when it is built: the marker in every interface token
/// (``RPCHeader``) and the stability level of the objects this process hosts
/// (``BinderStability``).
///
/// A process talking to framework services over `/dev/binder` is a
/// ``system`` process, the default. A vendor HAL client or service on
/// `/dev/vndbinder` must be ``vendor``: vendor processes reject the `SYST`
/// marker, and refuse to call back into an object marked ``BinderStability/system``.
///
/// Set ``local`` once, before the first transaction. The values are read when
/// a parcel is written, so changing it while calls are in flight mixes the two.
public enum BinderPartition: UInt8, Equatable, Hashable, Sendable, CaseIterable {

    /// The system image: `SYST` tokens, objects marked ``BinderStability/system``.
    case system

    /// A vendor (VNDK) build: `VNDR` tokens, objects marked ``BinderStability/vendor``.
    case vendor

    /// A recovery build: `RECO` tokens, objects marked ``BinderStability/system``,
    /// as libbinder does in recovery.
    case recovery
}

public extension BinderPartition {

    /// The partition this process presents itself as. ``system`` unless set.
    static var local: BinderPartition {
        get { scoped ?? BinderPartition(rawValue: storage.load(ordering: .relaxed)) ?? .system }
        set { storage.store(newValue.rawValue, ordering: .relaxed) }
    }

    /// The marker this partition's libbinder writes in interface tokens and
    /// expects in the ones it reads.
    var header: RPCHeader {
        switch self {
        case .system: return .system
        case .vendor: return .vendor
        case .recovery: return .recovery
        }
    }

    /// The level this partition's libbinder marks the objects it hosts with,
    /// `Stability::getLocalLevel()`.
    var stability: BinderStability {
        switch self {
        case .system, .recovery: return .system
        case .vendor: return .vendor
        }
    }
}

internal extension BinderPartition {

    /// Overrides ``local`` for one task, so tests can write vendor parcels
    /// without changing the process setting under tests running beside them.
    @TaskLocal static var scoped: BinderPartition?
}

private let storage = Atomic<UInt8>(BinderPartition.system.rawValue)
