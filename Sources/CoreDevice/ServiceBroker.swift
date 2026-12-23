import Foundation
import XPC

protocol DeveloperServices: AnyObject {
    func hold() throws
    func open(_ service: ServiceBroker.Service) throws -> any Wire
}

/// Local XPC vends descriptors inside the owner's existing CoreDevice pairing.
/// No client-provided service name, host, port, identity or launch argument.
final class ServiceBroker: DeveloperServices {
    enum Service {
        case accessibility
        case hid
    }

    static let hidFeature = "com.apple.coredevice.feature.remote.universalhidservice"
    private let connection: xpc_connection_t
    private let id: UUID
    private let version: String
    private let lifetime: xpc_connection_t
    private let assertion = Assertion()

    /// CoreDevice connects back to the endpoint for the life of its assertion.
    /// Retain that peer until the broker closes, including during a quiet session.
    private final class Assertion: @unchecked Sendable {
        private let lock = NSLock()
        private var peer: xpc_connection_t?

        func accept(_ connection: xpc_connection_t) {
            lock.withLock {
                if let peer { xpc_connection_cancel(peer) }
                peer = connection
                xpc_connection_set_event_handler(connection) { _ in }
                xpc_connection_activate(connection)
            }
        }

        deinit { if let peer { xpc_connection_cancel(peer) } }
    }

    init(id: UUID, version: String) throws {
        self.id = id
        self.version = version
        connection = xpc_connection_create_mach_service("com.apple.CoreDevice.CoreDeviceService", nil, 0)
        xpc_connection_set_event_handler(connection) { _ in }
        xpc_connection_activate(connection)
        lifetime = xpc_connection_create(nil, nil)
        xpc_connection_set_event_handler(lifetime) { [weak assertion] event in
            guard xpc_get_type(event) == XPC_TYPE_CONNECTION else { return }
            assertion?.accept(event)
        }
        xpc_connection_activate(lifetime)
    }

    deinit {
        xpc_connection_cancel(lifetime)
        xpc_connection_cancel(connection)
    }

    func hold() throws {
        let input = xpc_dictionary_create_empty()
        let requirements = xpc_dictionary_create_empty()
        let states = xpc_array_create_empty()
        for state in ["remoteServiceDiscoveryTrustedConnectivityAvailable", "coreDeviceServicesLoaded"] {
            let item = xpc_dictionary_create_empty()
            xpc_dictionary_set_string(item, "identifier", "com.apple.coredevice." + state)
            xpc_array_append_value(states, item)
        }
        xpc_dictionary_set_value(requirements, "deviceStates", states)
        xpc_dictionary_set_value(requirements, "capabilities", xpc_array_create_empty())
        xpc_dictionary_set_string(input, "reason", "MuseLink supervised session")
        xpc_dictionary_set_value(input, "requirements", requirements)
        xpc_dictionary_set_value(input, "endpoint", xpc_endpoint_create(lifetime))
        _ = try request("acquireusageassertion", input: input)
    }

    func open(_ service: Service) throws -> any Wire {
        let input = xpc_dictionary_create_empty()
        switch service {
        case .accessibility:
            xpc_dictionary_set_string(input, "serviceName", "com.apple.accessibility.axAuditDaemon.remoteAXService")
        case .hid:
            xpc_dictionary_set_string(input, "featureIdentifier", Self.hidFeature)
        }
        let output = try request("createservicesocket", input: input)
        guard let fd = xpc_dictionary_get_value(output, "fileDescriptor"), xpc_get_type(fd) == XPC_TYPE_FD
        else { throw Failure.serviceUnavailable }
        return try Channel(taking: xpc_fd_dup(fd))
    }

    static func versionValue(_ string: String) throws -> xpc_object_t {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { UInt64($0) }
        guard (1...5).contains(parts.count), numbers.count == parts.count else { throw Failure.protocolMismatch }
        let metadata = xpc_dictionary_create_empty()
        let components = xpc_array_create_empty()
        for i in 0..<5 {
            xpc_array_append_value(components, xpc_uint64_create(i < numbers.count ? numbers[i] : 0))
        }
        xpc_dictionary_set_value(metadata, "components", components)
        xpc_dictionary_set_string(metadata, "stringValue", string)
        xpc_dictionary_set_int64(metadata, "originalComponentsCount", Int64(numbers.count))
        return metadata
    }

    /// The reply is written once by libxpc and read only after the semaphore.
    private final class Reply: @unchecked Sendable {
        let completed = DispatchSemaphore(value: 0)
        var value: xpc_object_t?
    }

    private func request(_ action: String, input: xpc_object_t) throws -> xpc_object_t {
        let message = xpc_dictionary_create_empty()
        xpc_dictionary_set_string(message, "CoreDevice.actionIdentifier", "com.apple.coredevice.action." + action)
        xpc_dictionary_set_string(message, "CoreDevice.deviceIdentifier", id.uuidString)
        xpc_dictionary_set_string(message, "CoreDevice.invocationIdentifier", UUID().uuidString)
        xpc_dictionary_set_value(message, "CoreDevice.coreDeviceVersion", try Self.versionValue(version))
        xpc_dictionary_set_int64(message, "CoreDevice.CoreDeviceDDIProtocolVersion", 1)
        xpc_dictionary_set_value(message, "CoreDevice.input", input)
        let reply = Reply()
        xpc_connection_send_message_with_reply(connection, message, .global()) { value in
            reply.value = value
            reply.completed.signal()
        }
        guard reply.completed.wait(timeout: .now() + .seconds(8)) == .success else { throw Failure.timeout }
        guard let response = reply.value, xpc_get_type(response) == XPC_TYPE_DICTIONARY,
              xpc_dictionary_get_value(response, "CoreDevice.error") == nil
        else { throw Failure.serviceUnavailable }
        return xpc_dictionary_get_value(response, "CoreDevice.output") ?? xpc_dictionary_create_empty()
    }
}
