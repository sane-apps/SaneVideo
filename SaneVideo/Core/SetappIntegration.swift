import Foundation

#if SETAPP
    import Setapp
#endif

/// The Setapp build's hooks into the Setapp framework. Every body is empty unless the target
/// compiles with the SETAPP flag (the SaneVideoSetapp target only), so the direct and
/// App Store builds are unchanged.
@MainActor
enum SetappIntegration {
    /// Runs once at launch, before any window: blocks the requests the Setapp build may not make.
    static func activate() {
        #if SETAPP
            URLProtocol.registerClass(SetappBlockedRequestProtocol.self)
        #endif
    }

    /// Lets Setapp show this version's release notes once after an update.
    static func showReleaseNotesIfNeeded() {
        #if SETAPP
            SetappManager.shared.showReleaseNotesWindowIfNeeded()
        #endif
    }

    /// A real use of SaneVideo: a recording started or stopped, or an export or share started.
    static func reportUsage() {
        #if SETAPP
            SetappManager.shared.reportUsageEvent(.userInteraction)
        #endif
    }
}

/// Requests the Setapp build must never send. SaneUI holds licence and update checks for the
/// direct download, and Setapp handles licences and updates (Setapp guideline 7.1), so the Setapp
/// build refuses them. Usage pings are off in every channel since SaneUI 389ec1f; the
/// dist.saneapps.com block stays as a second line of defence. Huggingface model downloads the person starts are unaffected.
enum SetappNetworkPolicy {
    static let blockedHosts: Set<String> = [
        "dist.saneapps.com", // former usage-ping host; pings are off in every channel
        "api.lemonsqueezy.com", // licence-key checks
        "sanevideo.com", // Sparkle appcast
        "dist.sanevideo.com" // direct downloads
    ]

    static func blocks(_ url: URL?) -> Bool {
        guard let host = url?.host?.lowercased() else { return false }
        return blockedHosts.contains(host) || blockedHosts.contains { host.hasSuffix(".\($0)") }
    }
}

/// Registered only by the Setapp build (`SetappIntegration.activate`). Fails a blocked request at
/// once, without touching the network.
final class SetappBlockedRequestProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        SetappNetworkPolicy.blocks(request.url)
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
    }

    override func stopLoading() {}
}
