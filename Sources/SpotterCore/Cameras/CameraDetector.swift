import Foundation

/// Works out who made a camera by asking where it's pointing in each make's own way. Nothing it
/// sends moves a camera.
public struct CameraDetector: Sendable {
    /// What one way of asking came to.
    enum Answer: Equatable, Sendable { case yes, wantsLogin, no }

    /// Asks `host` the way this make is asked (`.marshall` stands for any camera on the usual VISCA port).
    let ask: @Sendable (_ host: String, _ make: CameraMake) async -> Answer

    public init() { ask = Self.askCamera }
    init(ask: @escaping @Sendable (String, CameraMake) async -> Answer) { self.ask = ask }

    /// The make, or nil when nothing answered. An AViPAS AV-2000 shows up as `.marshall` here,
    /// because they answer alike; its video address tells it apart (`CameraConfig.learnMake`).
    public func make(of host: String) async -> CameraMake? {
        async let canon = ask(host, .canon)
        async let usual = ask(host, .marshall)
        async let avipas = ask(host, .avipas)
        async let blackmagic = ask(host, .blackmagic)
        let (c, u, a, b) = await (canon, usual, avipas, blackmagic)
        if b == .yes { return .blackmagic }
        // Canons can answer VISCA too, so their own protocol is the surer sign.
        if c == .yes { return .canon }
        if u == .yes { return .marshall }
        if a == .yes { return .avipas }
        // Plenty of devices lock their whole web page, so a login prompt only counts when nothing
        // else answered.
        return c == .wantsLogin ? .canon : nil
    }

    @Sendable static func askCamera(_ host: String, _ make: CameraMake) async -> Answer {
        if make == .blackmagic { return await BlackmagicClient.isCamera(host: host) ? .yes : .no }
        if make == .canon {
            do {
                _ = try await CanonClient(host: host, timeout: 1.5).status()
                return .yes
            } catch CanonError.needsLogin {
                return .wantsLogin
            } catch CanonError.camera {
                return .yes  // refused, but in Canon's own words
            } catch {
                return .no
            }
        }
        let client = ViscaClient(host: host, port: UInt16(make.controlPort), framing: make.framing)
        let answered = (try? await client.panTiltPosition()) != nil
        await client.close()
        return answered ? .yes : .no
    }
}
