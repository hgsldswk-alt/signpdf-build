import MultipeerConnectivity
import SwiftUI

@MainActor
final class NearbyTransfer: NSObject, ObservableObject, MCNearbyServiceAdvertiserDelegate,
                            MCNearbyServiceBrowserDelegate, MCSessionDelegate {
    static let service = "signpdf-sync"
    static let resource = "document.signpdf"
    @Published private(set) var peers: [MCPeerID] = []
    @Published private(set) var progress = false
    @Published private(set) var failed = false
    @Published private(set) var sent = false
    let code = String(format: "%06d", Int.random(in: 0...999_999))
    let peer = MCPeerID(displayName: "PDF " + String(UUID().uuidString.prefix(5)))

    private var advertiser: MCNearbyServiceAdvertiser?
    private var discovery: MCNearbyServiceBrowser?
    private var connection: MCSession?
    private var connectedPeer: MCPeerID?
    private var active = false
    private var attempts = 0
    private var sending: Progress?
    private var timeout: Task<Void, Never>?
    private var requested: URL?
    private var receipt: ((URL) -> Void)?

    func start(sending url: URL?, received: @escaping (URL) -> Void) {
        guard !active else { return }
        active = true
        requested = url
        receipt = received
        let connection = MCSession(peer: peer, securityIdentity: nil, encryptionPreference: .required)
        connection.delegate = self
        self.connection = connection
        if url == nil {
            let advertiser = MCNearbyServiceAdvertiser(peer: peer, discoveryInfo: nil, serviceType: Self.service)
            advertiser.delegate = self
            self.advertiser = advertiser
            advertiser.startAdvertisingPeer()
        } else {
            let discovery = MCNearbyServiceBrowser(peer: peer, serviceType: Self.service)
            discovery.delegate = self
            self.discovery = discovery
            discovery.startBrowsingForPeers()
        }
    }

    func stop() {
        active = false
        timeout?.cancel()
        sending?.cancel()
        advertiser?.stopAdvertisingPeer()
        discovery?.stopBrowsingForPeers()
        connection?.disconnect()
        advertiser = nil
        discovery = nil
        connection = nil
        connectedPeer = nil
        receipt = nil
    }

    func invite(_ peer: MCPeerID, code: String) {
        guard let discovery, let connection, !progress, !sent, Self.validCode(code) else { return }
        connectedPeer = peer
        failed = false
        progress = true
        discovery.invitePeer(peer, to: connection, withContext: Data(code.utf8), timeout: 20)
        timeout?.cancel()
        timeout = Task {
            try? await Task.sleep(for: .seconds(22))
            if !Task.isCancelled, active, progress, sending == nil { fail() }
        }
    }

    nonisolated static func validCode(_ value: String) -> Bool {
        value.utf8.count == 6 && value.utf8.allSatisfy { (48...57).contains($0) }
    }

    private func fail() {
        failed = true
        progress = false
        connectedPeer = nil
        sending?.cancel()
        sending = nil
        connection?.disconnect()
    }

    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID,
                                withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        Task { @MainActor in
            guard active, advertiser === self.advertiser, let connection, connectedPeer == nil, attempts < 8 else {
                invitationHandler(false, nil)
                return
            }
            guard context == Data(code.utf8) else {
                attempts += 1
                if attempts == 8 { advertiser.stopAdvertisingPeer(); fail() }
                invitationHandler(false, nil)
                return
            }
            connectedPeer = peerID
            progress = true
            invitationHandler(true, connection)
        }
    }

    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        Task { @MainActor in if active, advertiser === self.advertiser { fail() } }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID,
                            withDiscoveryInfo info: [String: String]?) {
        Task { @MainActor in
            if active, browser === discovery, !peers.contains(peerID) { peers.append(peerID) }
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        Task { @MainActor in if browser === discovery { peers.removeAll { $0 == peerID } } }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        Task { @MainActor in if active, browser === discovery { fail() } }
    }

    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor in
            guard active, session === connection, peerID == connectedPeer else { return }
            if state == .connected, let requested {
                send(requested, via: session, to: peerID)
            } else if state == .notConnected, !sent {
                fail()
            }
        }
    }

    private func send(_ url: URL, via session: MCSession, to peerID: MCPeerID) {
        timeout?.cancel()
        sending = session.sendResource(at: url, withName: Self.resource, toPeer: peerID, withCompletionHandler: { problem in
            Task { @MainActor in
                guard self.active, session === self.connection else { return }
                self.sending = nil
                if problem == nil {
                    self.sent = true
                    self.progress = false
                } else {
                    self.fail()
                }
            }
        })
        if sending == nil { fail() }
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {}

    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String,
                             fromPeer peerID: MCPeerID) {}

    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String,
                             fromPeer peerID: MCPeerID, with progress: Progress) {}

    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String,
                             fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {
        let staged: URL? = {
            guard error == nil, resourceName == "document.signpdf", let localURL,
                  let size = try? localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  (1...SigningTransfer.maximumBytes).contains(size) else { return nil }
            let target = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".signpdf")
            do { try PDFWork.copy(localURL, to: target); return target }
            catch { try? FileManager.default.removeItem(at: target); return nil }
        }()
        Task { @MainActor in
            defer { if let staged { try? FileManager.default.removeItem(at: staged) } }
            guard active, session === connection, peerID == connectedPeer, requested == nil else { return }
            guard let staged else { fail(); return }
            progress = false
            receipt?(staged)
        }
    }
}

struct NearbyTransferPanel: View {
    @ObservedObject var session: Session
    @StateObject private var transfer = NearbyTransfer()
    @State private var code = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if session.nearbyFile == nil {
                VStack(alignment: .leading, spacing: 7) {
                    IconBadge(symbol: "dot.radiowaves.left.and.right", accent: .mint)
                    Text(transfer.peer.displayName).font(.headline)
                    Text(transfer.code).font(.system(.largeTitle, design: .rounded).bold()).monospacedDigit()
                    Text(L.t("core.nearbyReceiverHint")).font(.footnote).foregroundStyle(Theme.muted)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12).paperCard()
            } else if !transfer.sent {
                Text(L.t("core.nearbySenderHint")).font(.footnote).foregroundStyle(Theme.muted)
                TextField(L.t("core.pairingCode"), text: $code)
                    .keyboardType(.numberPad).textFieldStyle(.roundedBorder).frame(minHeight: 44)
                    .accessibilityIdentifier("nearby.code")
                ForEach(transfer.peers, id: \.self) { peer in
                    PrimaryButton(title: peer.displayName, icon: "iphone", id: "nearby.send", secondary: true) {
                        transfer.invite(peer, code: code)
                    }
                    .disabled(!NearbyTransfer.validCode(code) || transfer.progress)
                }
                if transfer.peers.isEmpty, !transfer.failed { ProgressView(L.t("core.findingPeer")) }
            }
            if transfer.progress { ProgressView(L.t("common.working")) }
            if transfer.failed {
                Label(L.t("core.nearbyFailed"), systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(Theme.muted)
            }
            if transfer.sent {
                Label(L.t("core.nearbySent"), systemImage: "checkmark.circle")
                    .font(.headline).foregroundStyle(Theme.darkGreen)
            }
        }
        .onAppear {
            transfer.start(sending: session.nearbyFile) { url in session.stageIncomingTransfer(url) }
        }
        .onDisappear { transfer.stop() }
    }
}
