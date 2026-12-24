// Tests for UpdaterService - Sparkle auto-update integration

import Testing
import Foundation
@testable import SaneVideo

@Suite("UpdaterService Tests")
struct UpdaterServiceTests {
    @MainActor
    @Test("Hosted tests cannot initiate update checks or persist Sparkle settings")
    func updateChecksStayOffline() {
        let service = UpdaterService()
        #expect(!service.isUpdaterActive)
        #expect(!service.canCheckForUpdates)
        #expect(!service.automaticallyChecksForUpdates)
        #expect(service.updateCheckFrequency == .daily)
    }

    @MainActor
    @Test("UpdaterService accepts valid appcast feeds")
    func appcastValidationAcceptsRSS() {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0">
          <channel>
            <title>SaneVideo Updates</title>
            <item>
              <title>Version 1.0</title>
            </item>
          </channel>
        </rss>
        """

        #expect(UpdaterService.looksLikeAppcastFeed(Data(xml.utf8)))
    }

    @Test("UpdaterService rejects non-appcast responses")
    func appcastValidationRejectsHTML() {
        let html = """
        <html>
          <head><title>Coming Soon</title></head>
          <body>Parking page</body>
        </html>
        """

        #expect(!UpdaterService.looksLikeAppcastFeed(Data(html.utf8)))
    }

    @Test("A fresh install of the direct download looks for updates by itself")
    func freshInstallChecksForUpdates() {
        #expect(Bundle.main.object(forInfoDictionaryKey: "SUEnableAutomaticChecks") as? Bool == true)
    }
}
