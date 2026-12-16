// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import Foundation
import Network
import OpenSnekCore
import OpenSnekHardware

/// Routes each decoded request to the backend.
private struct BackgroundServiceRequestHandler: Sendable {
    private let backend: any DeviceBackend

    init(backend: any DeviceBackend) { self.backend = backend }

    func handle(_ request: BackgroundServiceRequestEnvelope) async -> BackgroundServiceResponseEnvelope { do { return try await makeResponse(for: request) } catch { return BackgroundServiceResponseEnvelope(payload: nil, error: error.localizedDescription) } }

    private func makeResponse(for request: BackgroundServiceRequestEnvelope) async throws -> BackgroundServiceResponseEnvelope {
        let payload: Data

        switch request.method {
        case .ping: payload = try BackendCodec.encode(true)
        case .listDevices: payload = try BackendCodec.encode(try await backend.listDevices())
        case .readState:
            let device = try decodePayload(MouseDevice.self, from: request.payload)
            payload = try BackendCodec.encode(try await backend.readState(device: device))
        case .readDpiStagesFast:
            let device = try decodePayload(MouseDevice.self, from: request.payload)
            payload = try BackendCodec.encode(try await backend.readDpiStagesFast(device: device))
        case .shouldUseFastDPIPolling:
            let device = try decodePayload(MouseDevice.self, from: request.payload)
            payload = try BackendCodec.encode(await backend.shouldUseFastDPIPolling(device: device))
        case .usbControlAvailability:
            let device = try decodePayload(MouseDevice.self, from: request.payload)
            payload = try BackendCodec.encode(try await backend.usbControlAvailability(device: device))
        case .dpiUpdateTransportStatus:
            let device = try decodePayload(MouseDevice.self, from: request.payload)
            payload = try BackendCodec.encode(await backend.dpiUpdateTransportStatus(device: device))
        case .hidAccessStatus:
            let forceRefresh = (try? decodePayload(Bool.self, from: request.payload)) ?? true
            if let backend = backend as? any HIDAccessRefreshControllingBackend { payload = try BackendCodec.encode(await backend.hidAccessStatus(forceRefresh: forceRefresh)) } else { payload = try BackendCodec.encode(await backend.hidAccessStatus()) }
        case .apply:
            let applyRequest = try decodePayload(ApplyRequest.self, from: request.payload)
            if let backend = backend as? any ApplyOptionsSupportingBackend {
                payload = try BackendCodec.encode(try await backend.apply(device: applyRequest.device, patch: applyRequest.patch, options: applyRequest.options))
            } else {
                payload = try BackendCodec.encode(try await backend.apply(device: applyRequest.device, patch: applyRequest.patch))
            }
        case .listOnboardProfiles:
            let device = try decodePayload(MouseDevice.self, from: request.payload)
            payload = try BackendCodec.encode(try await backend.listOnboardProfiles(device: device))
        case .readOnboardProfile:
            let onboardRequest = try decodePayload(OnboardProfileIDRequest.self, from: request.payload)
            payload = try BackendCodec.encode(try await backend.readOnboardProfile(device: onboardRequest.device, profileID: onboardRequest.profileID))
        case .readOnboardProfileCore:
            let onboardRequest = try decodePayload(OnboardProfileIDRequest.self, from: request.payload)
            payload = try BackendCodec.encode(try await backend.readOnboardProfileCore(device: onboardRequest.device, profileID: onboardRequest.profileID))
        case .readOnboardProfileMetadata:
            let onboardRequest = try decodePayload(OnboardProfileIDRequest.self, from: request.payload)
            payload = try BackendCodec.encode(try await backend.readOnboardProfileMetadata(device: onboardRequest.device, profileID: onboardRequest.profileID))
        case .readOnboardProfileButtonBindings:
            let onboardRequest = try decodePayload(OnboardProfileIDRequest.self, from: request.payload)
            payload = try BackendCodec.encode(try await backend.readOnboardProfileButtonBindings(device: onboardRequest.device, profileID: onboardRequest.profileID))
        case .createOnboardProfile:
            let onboardRequest = try decodePayload(OnboardProfileCreateRequest.self, from: request.payload)
            payload = try BackendCodec.encode(try await backend.createOnboardProfile(device: onboardRequest.device, mutation: onboardRequest.mutation, targetProfileID: onboardRequest.targetProfileID, replaceAssignedProfile: onboardRequest.replaceAssignedProfile))
        case .renameOnboardProfile:
            let onboardRequest = try decodePayload(OnboardProfileRenameRequest.self, from: request.payload)
            payload = try BackendCodec.encode(try await backend.renameOnboardProfile(device: onboardRequest.device, profileID: onboardRequest.profileID, name: onboardRequest.name))
        case .updateOnboardProfile:
            let onboardRequest = try decodePayload(OnboardProfileUpdateRequest.self, from: request.payload)
            payload = try BackendCodec.encode(try await backend.updateOnboardProfile(device: onboardRequest.device, profileID: onboardRequest.profileID, mutation: onboardRequest.mutation))
        case .projectOnboardProfileDPIToActiveLayer:
            let onboardRequest = try decodePayload(OnboardProfileDPIProjectionRequest.self, from: request.payload)
            payload = try BackendCodec.encode(try await backend.projectOnboardProfileDPIToActiveLayer(device: onboardRequest.device, profileID: onboardRequest.profileID, dpi: onboardRequest.dpi))
        case .deleteOnboardProfile:
            let onboardRequest = try decodePayload(OnboardProfileIDRequest.self, from: request.payload)
            payload = try BackendCodec.encode(try await backend.deleteOnboardProfile(device: onboardRequest.device, profileID: onboardRequest.profileID))
        case .activateOnboardProfile:
            let onboardRequest = try decodePayload(OnboardProfileIDRequest.self, from: request.payload)
            payload = try BackendCodec.encode(try await backend.activateOnboardProfile(device: onboardRequest.device, profileID: onboardRequest.profileID))
        case .refreshActiveOnboardProfile:
            let device = try decodePayload(MouseDevice.self, from: request.payload)
            payload = try BackendCodec.encode(try await backend.refreshActiveOnboardProfile(device: device))
        case .readLightingColor:
            let device = try decodePayload(MouseDevice.self, from: request.payload)
            payload = try BackendCodec.encode(try await backend.readLightingColor(device: device))
        case .startSoftwareLighting:
            let lightingRequest = try decodePayload(SoftwareLightingStartRequest.self, from: request.payload)
            payload = try BackendCodec.encode(try await backend.startSoftwareLighting(device: lightingRequest.device, request: lightingRequest.request))
        case .stopSoftwareLighting:
            if let stopRequest = try? decodePayload(SoftwareLightingStopRequest.self, from: request.payload) {
                payload = try BackendCodec.encode(await backend.stopSoftwareLighting(device: stopRequest.device))
            } else {
                let statusRequest = try decodePayload(SoftwareLightingStatusRequest.self, from: request.payload)
                payload = try BackendCodec.encode(await backend.stopSoftwareLighting(deviceID: statusRequest.deviceID))
            }
        case .stopAllSoftwareLighting: payload = try BackendCodec.encode(await backend.stopAllSoftwareLighting())
        case .softwareLightingStatus:
            let statusRequest = try decodePayload(SoftwareLightingStatusRequest.self, from: request.payload)
            payload = try BackendCodec.encode(await backend.softwareLightingStatus(deviceID: statusRequest.deviceID))
        case .debugUSBReadButtonBinding:
            let bindingRequest = try decodePayload(ButtonBindingReadRequest.self, from: request.payload)
            payload = try BackendCodec.encode(try await backend.debugUSBReadButtonBinding(device: bindingRequest.device, slot: bindingRequest.slot, profile: bindingRequest.profile))
        case .v3ProfileButton:
            let binding = try decodePayload(V3ProfileButton.Request.self, from: request.payload)
            payload = try BackendCodec.encode(try await backend.v3ProfileButton(binding))
        case .updateThumbPaddle:
            let binding = try decodePayload(HostThumbPaddleBinding.Request.self, from: request.payload)
            payload = try BackendCodec.encode(try await backend.updateThumbPaddle(binding))
        case .subscribeStateUpdates: payload = try BackendCodec.encode(true)
        }

        return BackgroundServiceResponseEnvelope(payload: payload, error: nil)
    }

    private func decodePayload<T: Decodable>(_ type: T.Type, from payload: Data?) throws -> T {
        guard let payload else { throw BackgroundServiceTransportError.missingPayload }
        return try BackendCodec.decode(type, from: payload)
    }
}

/// A single acknowledged subscription and its network connection.
private final class BackgroundServiceSubscriberSession: Sendable {
    let id = UUID()
    let initialPresence: CrossProcessClientPresence
    let supportsWindowReopen: Bool
    private let supportsHIDAccessStatus: Bool
    private let connection: NWConnection

    init(connection: NWConnection, subscription: StreamSubscriptionRequest) {
        self.connection = connection
        supportsHIDAccessStatus = subscription.supportsHIDAccessStatus == true
        supportsWindowReopen = subscription.supportsWindowReopen == true
        initialPresence = CrossProcessClientPresence(sourceProcessID: subscription.sourceProcessID, selectedDeviceID: subscription.selectedDeviceID)
    }

    func run(onPresenceUpdate: (CrossProcessClientPresence) async -> Void) async {
        do {
            while !Task.isCancelled {
                let frame = try await BackgroundServiceTransport.receiveFrame(from: connection, maximumLength: 64 * 1024)
                let envelope = try BackendCodec.decode(BackgroundServiceStreamClientEnvelope.self, from: frame)
                switch envelope.event {
                case .clientPresence:
                    guard let payload = envelope.payload else { throw BackgroundServiceTransportError.missingPayload }
                    let presence = try BackendCodec.decode(CrossProcessClientPresence.self, from: payload)
                    guard presence.sourceProcessID == initialPresence.sourceProcessID else { continue }
                    await onPresenceUpdate(presence)
                }
            }
        } catch BackgroundServiceTransportError.connectionClosed {} catch { if !Task.isCancelled { AppLog.debug("Service", "subscriber session ended: \(error.localizedDescription)") } }
    }

    func sendStateUpdate(_ update: BackendStateUpdate) async throws {
        if case .hidAccessStatus = update, !supportsHIDAccessStatus { return }
        try await send(BackgroundServiceStreamServerEnvelope(event: .stateUpdate, payload: try BackendCodec.encode(update)))
    }

    func sendControl(_ event: BackgroundServiceStreamServerEvent) async throws { try await send(BackgroundServiceStreamServerEnvelope(event: event, payload: nil)) }

    func cancel() { connection.cancel() }

    private func send(_ envelope: BackgroundServiceStreamServerEnvelope) async throws { try await BackgroundServiceTransport.withDeadline(.seconds(2)) { [connection] in try await BackgroundServiceTransport.sendFrame(try BackendCodec.encode(envelope), over: connection) } }
}

/// Keeps the presence callback and subscription ownership in one Main Actor turn.
@MainActor private final class BackgroundServiceSubscriberRegistry {
    private var sessions: [Int32: BackgroundServiceSubscriberSession] = [:]
    private var isClosed = false
    private let onPresenceUpdate: @MainActor @Sendable (CrossProcessClientPresence) -> Void
    private let onDisconnect: @MainActor @Sendable (Int32) -> Void

    nonisolated init(onPresenceUpdate: @escaping @MainActor @Sendable (CrossProcessClientPresence) -> Void, onDisconnect: @escaping @MainActor @Sendable (Int32) -> Void) {
        self.onPresenceUpdate = onPresenceUpdate
        self.onDisconnect = onDisconnect
    }

    func add(_ session: BackgroundServiceSubscriberSession) -> Bool {
        guard !isClosed else { return false }
        sessions.updateValue(session, forKey: session.initialPresence.sourceProcessID)?.cancel()
        onPresenceUpdate(session.initialPresence)
        return true
    }

    func record(_ presence: CrossProcessClientPresence, session: BackgroundServiceSubscriberSession) {
        guard sessions[presence.sourceProcessID]?.id == session.id else { return }
        onPresenceUpdate(presence)
    }

    func remove(_ session: BackgroundServiceSubscriberSession) {
        let processID = session.initialPresence.sourceProcessID
        guard sessions[processID]?.id == session.id else { return }
        sessions.removeValue(forKey: processID)
        session.cancel()
        onDisconnect(processID)
    }

    func closeAll() {
        isClosed = true
        for session in Array(sessions.values) { remove(session) }
    }

    func broadcast(_ update: BackendStateUpdate) async {
        // Remote clients already receive the charging flag in the accompanying snapshot.
        if case .chargingChanged = update { return }
        let currentSessions = Array(sessions.values)
        await withTaskGroup(of: Void.self) { group in for session in currentSessions { group.addTask { do { try await session.sendStateUpdate(update) } catch { await self.remove(session) } } } }
    }

    func requestOpenMainWindow() async -> Bool {
        for session in Array(sessions.values) where session.supportsWindowReopen {
            do {
                try await session.sendControl(.openMainWindowRequested)
                return true
            } catch { remove(session) }
        }
        return false
    }

    func requestOpenSettings() async -> Bool {
        let currentSessions = Array(sessions.values)
        return await withTaskGroup(of: Bool.self) { group in
            for session in currentSessions {
                group.addTask {
                    do {
                        try await session.sendControl(.openSettingsRequested)
                        return true
                    } catch {
                        await self.remove(session)
                        return false
                    }
                }
            }
            var delivered = false
            for await result in group { delivered = delivered || result }
            return delivered
        }
    }
}

/// Coordinates background service host behavior.
final class BackgroundServiceHost: @unchecked Sendable {
    private let defaults: UserDefaults
    private let pid = ProcessInfo.processInfo.processIdentifier
    private let listener: NWListener
    private let backend: any DeviceBackend
    private let handler: BackgroundServiceRequestHandler
    private let subscribers: BackgroundServiceSubscriberRegistry
    private let queue = DispatchQueue(label: "io.opensnek.service.host")
    private let connectionsLock = NSLock()
    private var activeConnections: [UUID: NWConnection] = [:]
    private var isStopping = false
    private var publishedPort: Int?
    private static let maximumConnections = 32
    private var backendStateUpdatesTask: Task<Void, Never>?

    init(backend: any DeviceBackend, defaults: UserDefaults = .standard, remoteClientPresenceHandler: @escaping @MainActor @Sendable (CrossProcessClientPresence) -> Void = { _ in }, remoteClientDisconnectHandler: @escaping @MainActor @Sendable (Int32) -> Void = { _ in }) throws {
        self.defaults = defaults
        self.listener = try NWListener(using: BackgroundServiceTransport.listenerParameters())
        self.backend = backend
        self.handler = BackgroundServiceRequestHandler(backend: backend)
        subscribers = BackgroundServiceSubscriberRegistry(onPresenceUpdate: remoteClientPresenceHandler, onDisconnect: remoteClientDisconnectHandler)
    }

    func start() async throws {
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }

        let port = try await BackgroundServiceTransport.withDeadline(.seconds(3)) { [listener] in try await BackgroundServiceTransport.awaitReady(listener: listener) }
        try connectionsLock.withLock {
            guard !isStopping else { throw CancellationError() }
            let portValue = Int(port.rawValue)
            publishedPort = portValue
            defaults.removeObject(forKey: BackgroundServiceCoordinator.endpointDefaultsKey)
            defaults.set(portValue, forKey: BackgroundServiceCoordinator.portDefaultsKey)
            defaults.set(pid, forKey: BackgroundServiceCoordinator.pidDefaultsKey)
            defaults.synchronize()
            startBroadcastingBackendStateUpdates()
        }
        AppLog.info("Service", "background service published pid=\(pid) port=\(port.rawValue)")
    }

    @MainActor func stop() {
        subscribers.closeAll()
        let connections = connectionsLock.withLock {
            isStopping = true
            let connections = Array(activeConnections.values)
            activeConnections.removeAll()
            backendStateUpdatesTask?.cancel()
            backendStateUpdatesTask = nil
            if let publishedPort, defaults.integer(forKey: BackgroundServiceCoordinator.pidDefaultsKey) == pid, defaults.integer(forKey: BackgroundServiceCoordinator.portDefaultsKey) == publishedPort {
                defaults.removeObject(forKey: BackgroundServiceCoordinator.endpointDefaultsKey)
                defaults.removeObject(forKey: BackgroundServiceCoordinator.portDefaultsKey)
                defaults.removeObject(forKey: BackgroundServiceCoordinator.pidDefaultsKey)
                defaults.synchronize()
            }
            publishedPort = nil
            return connections
        }
        listener.cancel()
        for connection in connections { connection.cancel() }
    }

    func requestOpenMainWindow() async -> Bool { await subscribers.requestOpenMainWindow() }

    func requestOpenSettingsForConnectedClients() async -> Bool { await subscribers.requestOpenSettings() }

    private func accept(_ connection: NWConnection) {
        let id = UUID()
        let accepted = connectionsLock.withLock {
            guard !isStopping, activeConnections.count < Self.maximumConnections else { return false }
            activeConnections[id] = connection
            return true
        }
        guard accepted else {
            connection.cancel()
            return
        }
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let connection else { return }
            switch state {
            case .ready:
                connection.stateUpdateHandler = nil
                if let self { self.handle(connection, id: id) } else { connection.cancel() }
            case .waiting(let error), .failed(let error):
                connection.stateUpdateHandler = nil
                AppLog.warning("Service", "background service connection failed: \(error.localizedDescription)")
                self?.removeConnection(id)
                connection.cancel()
            case .cancelled:
                connection.stateUpdateHandler = nil
                self?.removeConnection(id)
            default: break
            }
        }
        connection.start(queue: queue)
    }

    private func removeConnection(_ id: UUID) { _ = connectionsLock.withLock { activeConnections.removeValue(forKey: id) } }

    private func handle(_ connection: NWConnection, id: UUID) {
        let handler = self.handler
        let subscribers = self.subscribers
        Task { [weak self, backend] in
            defer {
                connection.cancel()
                self?.removeConnection(id)
            }
            do {
                let requestData = try await BackgroundServiceTransport.withDeadline(.seconds(3)) { try await BackgroundServiceTransport.receiveFrame(from: connection, maximumLength: 1_048_576) }
                let request = try BackendCodec.decode(BackgroundServiceRequestEnvelope.self, from: requestData)

                if request.method == .subscribeStateUpdates {
                    guard let payload = request.payload else { throw BackgroundServiceTransportError.missingPayload }
                    let subscription = try BackendCodec.decode(StreamSubscriptionRequest.self, from: payload)
                    let session = BackgroundServiceSubscriberSession(connection: connection, subscription: subscription)
                    let response = BackgroundServiceResponseEnvelope(supportsWindowReopen: true, payload: try BackendCodec.encode(true), error: nil)
                    try await BackgroundServiceTransport.withDeadline(.seconds(2)) { try await BackgroundServiceTransport.sendFrame(try BackendCodec.encode(response), over: connection) }
                    // A state event must never overtake the subscription acknowledgment.
                    guard await subscribers.add(session) else { return }
                    if let local = backend as? LocalBridgeBackend { await local.publishSnapshotIfService() }
                    await session.run { presence in await subscribers.record(presence, session: session) }
                    await subscribers.remove(session)
                    return
                }

                let response: BackgroundServiceResponseEnvelope
                if request.method == .ping { response = BackgroundServiceResponseEnvelope(payload: try BackendCodec.encode(true), error: nil) } else { response = await handler.handle(request) }
                try await BackgroundServiceTransport.withDeadline(.seconds(2)) { try await BackgroundServiceTransport.sendFrame(try BackendCodec.encode(response), over: connection) }
            } catch BackgroundServiceTransportError.connectionClosed {} catch { AppLog.debug("Service", "background service request ended: \(error.localizedDescription)") }
        }
    }

    private func startBroadcastingBackendStateUpdates() {
        backendStateUpdatesTask?.cancel()
        backendStateUpdatesTask = Task { [backend, subscribers] in
            let stream = await backend.stateUpdates()
            for await update in stream { await subscribers.broadcast(update) }
        }
    }
}
