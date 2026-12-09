//
//  BinderPartitionTests.swift
//  Binder
//

import CBinder
import Testing

@testable import Binder

/// The partition setting and the header and stability it implies.
@Suite struct BinderPartitionTests {

    @Test func partitionsMatchLibbinderBuilds() {
        #expect(BinderPartition.system.header == .system)
        #expect(BinderPartition.system.stability == .system)
        #expect(BinderPartition.vendor.header == .vendor)
        #expect(BinderPartition.vendor.stability == .vendor)
        // libbinder in recovery keeps system stability but its own marker.
        #expect(BinderPartition.recovery.header == .recovery)
        #expect(BinderPartition.recovery.stability == .system)
    }

    @Test func systemIsTheDefault() {
        #expect(BinderPartition.local == .system)
        #expect(RPCHeader.local == .system)
        #expect(BinderStability.local == .system)
    }

    @Test func vendorProcessWritesVendorTokens() throws {
        try BinderPartition.$scoped.withValue(.vendor) {
            var request = Parcel()
            request.appendInterfaceToken("android.hardware.IExample")
            var reader = request.reader()
            _ = try reader.readInt32()
            _ = try reader.readInt32()
            #expect(try reader.readInt32() == RPCHeader.vendor.value)

            // A vendor stub accepts it, and a system one refuses it.
            reader = request.reader()
            try reader.enforceInterface("android.hardware.IExample")
            reader = request.reader()
            #expect(throws: ParcelError.self) {
                try reader.enforceInterface("android.hardware.IExample", header: .system)
            }
        }
    }

    @Test func vendorProcessMarksItsObjectsVendor() throws {
        try BinderPartition.$scoped.withValue(.vendor) {
            var parcel = Parcel()
            parcel.appendStrongBinder(BinderStub(descriptor: "android.hardware.IExample"))
            var reader = parcel.reader()
            _ = try reader.read(count: MemoryLayout<flat_binder_object>.size)
            #expect(try reader.readInt32() == Int32(BinderStability.vendor.rawValue))
        }
    }

    @Test func nullBinderStaysUndeclared() throws {
        try BinderPartition.$scoped.withValue(.vendor) {
            var parcel = Parcel()
            parcel.appendStrongBinder(nil)
            var reader = parcel.reader()
            _ = try reader.read(count: MemoryLayout<flat_binder_object>.size)
            #expect(try reader.readInt32() == 0)
        }
    }
}
