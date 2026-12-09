//
//  BinderStability.swift
//  Binder
//

/// The stability level libbinder writes after every strong binder.
///
/// Since Android 11 each binder object in a parcel is followed by an `int32`
/// naming the partitions its interface is stable across (`Stability::Level`
/// in `libbinder`). The receiver records it on the binder it unflattens and
/// checks it before every user transaction: a process built into the system
/// image refuses to call a binder whose level does not include ``system``, and
/// rejects a binder written with a different level than it already holds for
/// the same object. So the value is part of the wire format, not metadata.
public enum BinderStability: Int16, Sendable, CaseIterable {

    /// No level declared. Always the level of a null binder.
    case undeclared = 0

    /// Stable within the vendor partition.
    case vendor = 0b000011

    /// Stable within the system partition, which is what libbinder in an
    /// Android app or system service marks its own objects with.
    case system = 0b001100

    /// Stable across partitions, for interfaces declared in a VINTF manifest.
    case vintf = 0b111111
}

public extension BinderStability {

    /// The level this process marks the objects it hosts with.
    ///
    /// Matches `Stability::getLocalLevel()`: ``system`` unless
    /// ``BinderPartition/local`` says this is a vendor process.
    static var local: BinderStability { BinderPartition.local.stability }
}
