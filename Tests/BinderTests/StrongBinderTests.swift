//
//  StrongBinderTests.swift
//  Binder
//

import CBinder
import Synchronization
import Testing

@testable import Binder

/// Strong binders in parcels, and delivering calls to hosted implementations.
///
/// Translating objects for the driver needs a connection, so it is left to a
/// device. What is covered here is everything either side of it: the wire
/// layout libbinder expects, the in-process path generated interfaces take
/// when a stub is called directly, the registry that keeps one node per
/// implementation, and the bridge from a serving thread to an async stub.
@Suite
struct StrongBinderTests {

    // MARK: - Wire layout

    @Test func nullBinderMatchesLibbinder() throws {
        var parcel = Parcel()
        parcel.appendStrongBinder(nil)

        // A BINDER_TYPE_BINDER of zeroes, then UNDECLARED stability. No offset
        // is recorded, as writeObject records none for a null binder.
        var null = flat_binder_object()
        null.hdr = binder_object_header(type: .binder)
        var expected = Parcel()
        expected.append(bitPattern: null)
        expected.append(Int32(0))
        #expect(parcel.bytes == expected.bytes)
        #expect(parcel.objectOffsets.isEmpty)

        var reader = parcel.reader()
        #expect(try reader.readStrongBinder() == nil)
        #expect(reader.isAtEnd)
    }

    @Test func localBinderIsANodeFollowedBySystemStability() throws {
        let stub = Echo()
        var parcel = Parcel()
        parcel.append(Int32(7))
        parcel.appendStrongBinder(stub)

        #expect(parcel.objectOffsets == [4])
        let size = MemoryLayout<flat_binder_object>.size
        #expect(parcel.count == 4 + size + 4)

        let object = Array(parcel.bytes[4 ..< 4 + size])
            .withUnsafeBytes { $0.loadUnaligned(as: flat_binder_object.self) }
        #expect(object.hdr.type == BinderType.binder.rawValue)
        #expect(FlatBinderObjectFlags(rawValue: object.flags).contains(.acceptsFDs))

        var reader = parcel.reader()
        _ = try reader.readInt32()
        _ = try reader.read(count: size)
        #expect(try reader.readInt32() == 0b001100)
    }

    @Test func stabilityLevelsMatchLibbinder() {
        #expect(BinderStability.undeclared.rawValue == 0)
        #expect(BinderStability.vendor.rawValue == 0b000011)
        #expect(BinderStability.system.rawValue == 0b001100)
        #expect(BinderStability.vintf.rawValue == 0b111111)
        #expect(BinderStability.local == .system)
    }

    // MARK: - In process

    @Test func inProcessReadReturnsTheSameInstance() throws {
        let stub = Echo()
        var parcel = Parcel()
        parcel.append("before")
        parcel.appendStrongBinder(stub)
        parcel.appendStrongBinder(nil)
        parcel.append("after")

        var reader = parcel.reader()
        #expect(try reader.readString() == "before")
        #expect(try reader.readStrongBinder() === stub)
        #expect(try reader.readStrongBinder() == nil)
        #expect(try reader.readString() == "after")
        #expect(reader.isAtEnd)
    }

    @Test func unattachedObjectIsRefused() throws {
        // What a raw reply from the low-level transact looks like: a handle in
        // the bytes, with nobody owning its reference.
        var parcel = Parcel()
        parcel.append(RemoteObject(handle: 3))
        parcel.append(Int32(BinderStability.system.rawValue))

        var reader = parcel.reader()
        #expect(throws: ParcelError.unresolvedBinder) {
            try reader.readStrongBinder()
        }
    }

    @Test func parcelsWithDifferentBindersAreNotEqual() {
        var first = Parcel()
        first.appendStrongBinder(Echo())
        var second = Parcel()
        second.appendStrongBinder(Echo())

        #expect(first.bytes == second.bytes)
        #expect(first != second)
        #expect(first == first)
    }

    @Test func callbackRoundTripsThroughAStub() async throws {
        // The shape of an AIDL `void register(ICallback cb)` whose service
        // calls straight back, with proxy and stub in one process.
        let callback = Echo()
        let service = Registry()

        var request = Parcel()
        request.appendInterfaceToken(Registry.descriptor)
        request.appendStrongBinder(callback)
        let reply = try await service.transact(code: Registry.register, data: request, flags: [])

        var reader = reply.reader()
        try reader.readException()
        #expect(try reader.readString() == "pong")
        #expect(service.registered.withLock { $0 } === callback)
    }

    // MARK: - Hosting

    @Test func oneNodePerImplementation() {
        let registry = LocalObjectRegistry()
        let stub = Echo()

        let first = registry.register(binder: stub, interfaceDescriptor: Echo.descriptor) { _ in nil }
        let second = registry.register(binder: stub, interfaceDescriptor: Echo.descriptor) { _ in nil }
        let other = registry.register(binder: Echo(), interfaceDescriptor: Echo.descriptor) { _ in nil }

        #expect(first === second)
        #expect(first !== other)
        #expect(first.binder === stub)
        #expect(registry.object(for: first.id) === first)
        #expect(registry.count == 2)
    }

    @Test func withdrawnImplementationGetsANewNode() {
        let registry = LocalObjectRegistry()
        let stub = Echo()

        let first = registry.register(binder: stub, interfaceDescriptor: Echo.descriptor) { _ in nil }
        registry.remove(first)
        let second = registry.register(binder: stub, interfaceDescriptor: Echo.descriptor) { _ in nil }

        #expect(first !== second)
        #expect(second.id != first.id)
        #expect(registry.object(for: first.id) == nil)
    }

    @Test func deliveryRunsTheStubWithTheDriversCaller() throws {
        let stub = Echo()
        var request = Parcel()
        request.appendInterfaceToken(Echo.descriptor)
        request.append("ping")

        let transaction = LocalObject.Transaction(
            code: Echo.echo,
            request: request,
            flags: [],
            senderProcessID: 4321,
            senderUserID: 1000
        )
        let reply = try #require(try BinderConnection.deliver(transaction, request: request, to: stub))

        var reader = reply.reader()
        try reader.readException()
        #expect(try reader.readString() == "ping")
        #expect(stub.lastCaller.withLock { $0 } == BinderCaller(processID: 4321, userID: 1000))
    }

    @Test func directCallsHaveNoCaller() async throws {
        let stub = Echo()
        var request = Parcel()
        request.appendInterfaceToken(Echo.descriptor)
        request.append("ping")
        _ = try await stub.transact(code: Echo.echo, data: request, flags: [])

        #expect(stub.lastCaller.withLock { $0 } == nil)
    }

    @Test func deliveryReportsStubFailures() throws {
        let transaction = LocalObject.Transaction(
            code: 99,
            request: Parcel(),
            flags: [],
            senderProcessID: 1,
            senderUserID: 0
        )
        // An unknown code is the stub's own error, which is not a BinderError.
        #expect(throws: BinderError.failedTransaction) {
            try BinderConnection.deliver(transaction, request: Parcel(), to: Echo())
        }

        let truncated = LocalObject.Transaction(
            code: Echo.echo,
            request: Parcel(),
            flags: [],
            senderProcessID: 1,
            senderUserID: 0
        )
        #expect(throws: BinderError.parcel(.endOfParcel)) {
            try BinderConnection.deliver(truncated, request: Parcel(), to: Echo())
        }
    }

    @Test func stagedMemoryHoldsItsCopy() {
        let staging = StagingArea()
        let bytes = staging.copy([UInt8]([1, 2, 3]))
        let empty = staging.copy([UInt8]())

        #expect(Array(bytes) == [1, 2, 3])
        #expect(empty.baseAddress != nil)
    }
}

// MARK: - Fixtures

/// Answers `echo(String)` with its argument, noting who asked.
private final class Echo: BinderStub, @unchecked Sendable {

    static let descriptor = "com.example.IEcho"
    static let echo: UInt32 = 1

    let lastCaller = Mutex<BinderCaller?>(nil)

    init() {
        super.init(descriptor: Self.descriptor)
    }

    override func onTransact(
        code: UInt32, data: inout Parcel.Reader, reply: inout Parcel, flags: TransactionFlags
    ) async throws -> Bool {
        guard code == Self.echo else {
            return try await super.onTransact(code: code, data: &data, reply: &reply, flags: flags)
        }
        try data.enforceInterface(Self.descriptor)
        let text = try data.readString()
        lastCaller.withLock { $0 = BinderCaller.current }
        reply.writeNoException()
        reply.append(text ?? "")
        return true
    }
}

/// Keeps a callback and calls it once, as `register(ICallback)` might.
private final class Registry: BinderStub, @unchecked Sendable {

    static let descriptor = "com.example.IRegistry"
    static let register: UInt32 = 1

    let registered = Mutex<(any IBinder)?>(nil)

    init() {
        super.init(descriptor: Self.descriptor)
    }

    override func onTransact(
        code: UInt32, data: inout Parcel.Reader, reply: inout Parcel, flags: TransactionFlags
    ) async throws -> Bool {
        guard code == Self.register else {
            return try await super.onTransact(code: code, data: &data, reply: &reply, flags: flags)
        }
        try data.enforceInterface(Self.descriptor)
        guard let callback = try data.readStrongBinder() else {
            throw BinderError.failedTransaction
        }
        registered.withLock { $0 = callback }

        var ping = Parcel()
        ping.appendInterfaceToken(Echo.descriptor)
        ping.append("pong")
        var answer = try await callback.transact(code: Echo.echo, data: ping, flags: []).reader()
        try answer.readException()

        reply.writeNoException()
        reply.append(try answer.readString() ?? "")
        return true
    }
}
