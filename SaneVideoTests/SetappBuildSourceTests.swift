// Pins SaneVideo's Setapp build (bundle ID com.sanevideo.app-setapp): its own target, scheme and
// configuration; the Setapp framework in that target only; no Sparkle, Donate, Sponsor, licence or
// "free" wording in it; usage events on real use; SaneUI's pings blocked; and direct and App Store
// targets that never see any of it. The test bundle builds without SETAPP, so source text is read.

import Foundation
@testable import SaneVideo
import Testing

@Suite("Setapp build source")
struct SetappBuildSourceTests {
    private static var projectRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func read(_ relativePath: String) throws -> String {
        try String(contentsOf: projectRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }

    private static func plist(_ relativePath: String) throws -> [String: Any] {
        let data = try Data(contentsOf: projectRoot.appendingPathComponent(relativePath))
        return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    /// The text of one target in project.yml, from its two-space heading to the next one.
    private static func yamlTarget(_ name: String, in yml: String) throws -> String {
        let body = try #require(yml.range(of: "\ntargets:\n"))
        let start = try #require(yml.range(of: "\n  \(name):\n", range: body.lowerBound ..< yml.endIndex))
        var text = ""
        for line in yml[start.upperBound...].split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("  "), !line.hasPrefix("   ") { break }
            text += line + "\n"
        }
        return text
    }

    /// The text of one `isa = PBXNativeTarget` block in the generated project, found by its name.
    private static func nativeTarget(named name: String, in project: String) throws -> String {
        let marker = "/* \(name) */ = {\n\t\t\tisa = PBXNativeTarget;"
        let start = try #require(project.range(of: marker))
        let end = try #require(project.range(of: "\n\t\t};", range: start.upperBound ..< project.endIndex))
        return String(project[start.lowerBound ..< end.upperBound])
    }

    /// Every `#if SETAPP` branch in a Swift file, up to its `#elseif`, `#else` or `#endif`,
    /// with `//` comments removed: the code and copy only the Setapp build compiles.
    private static func setappBranches(in source: String) -> [String] {
        var branches: [String] = []
        var current: String?
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "#if SETAPP" {
                current = ""
            } else if current != nil, trimmed.hasPrefix("#elseif") || trimmed == "#else" || trimmed == "#endif" {
                branches.append(current ?? "")
                current = nil
            } else if current != nil {
                let code = line.components(separatedBy: "//").first ?? ""
                current? += code + "\n"
            }
        }
        return branches
    }

    /// The contents of every double-quoted string literal in a piece of Swift source.
    private static func stringLiterals(in source: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #""((?:[^"\\]|\\.)*)""#) else { return [] }
        let range = NSRange(source.startIndex..., in: source)
        return regex.matches(in: source, range: range).compactMap { match in
            Range(match.range(at: 1), in: source).map { String(source[$0]) }
        }
    }

    private static let swiftFiles = [
        "SaneVideo/SaneVideoApp.swift",
        "SaneVideo/Core/OpenSourceRelease.swift",
        "SaneVideo/Core/SetappIntegration.swift",
        "SaneVideo/Core/Configuration/PricingConfiguration.swift",
        "SaneVideo/Services/Update/UpdaterService.swift",
        "SaneVideo/Views/SettingsView.swift"
    ]

    @Test("project.yml adds Release-Setapp, Setapp 5.6.0 and an arm64 SaneVideoSetapp target")
    func projectSpec() throws {
        let yml = try Self.read("project.yml")
        #expect(yml.contains("  Release-Setapp: release\n"))
        #expect(yml.contains("url: https://github.com/MacPaw/Setapp-framework.git\n    exactVersion: 5.6.0"))

        let app = try Self.yamlTarget("SaneVideoSetapp", in: yml)
        #expect(app.contains("PRODUCT_BUNDLE_IDENTIFIER: com.sanevideo.app-setapp\n"))
        #expect(app.contains("bundleId: com.sanevideo.app-setapp\n"))
        #expect(app.contains("PRODUCT_NAME: SaneVideo\n"))
        #expect(app.contains("INFOPLIST_FILE: SaneVideo/Info-Setapp.plist"))
        #expect(app.contains("CODE_SIGN_ENTITLEMENTS: SaneVideo/SaneVideoSetapp.entitlements"))
        #expect(app.contains("SWIFT_ACTIVE_COMPILATION_CONDITIONS: \"$(inherited) SETAPP\""))
        #expect(app.contains("CODE_SIGN_IDENTITY: \"Developer ID Application\""))
        #expect(app.contains("PROVISIONING_PROFILE_SPECIFIER: \"\""))
        #expect(app.contains("ENABLE_HARDENED_RUNTIME: YES"))
        // Apple silicon only, like every SaneVideo build; MPSupportedArchitectures says the same.
        #expect(app.contains("ARCHS: arm64\n"))
        #expect(app.contains("MACOSX_DEPLOYMENT_TARGET: 26.0\n"))
        #expect(app.contains("- path: Setapp/setappPublicKey.pem\n        buildPhase: resources"))
        #expect(app.contains("- package: Setapp"))
        #expect(!app.contains("Sparkle"))
        #expect(!app.contains("swiftformat"), "an archive must not rewrite its own sources")

        for name in ["SaneVideo", "SaneVideoAppStore", "SaneVideoTests"] {
            let target = try Self.yamlTarget(name, in: yml)
            #expect(!target.contains("package: Setapp"), "\(name) must not link Setapp")
            #expect(!target.contains("SETAPP"), "\(name) must not set the SETAPP flag")
        }
        for name in ["SaneVideo", "SaneVideoAppStore"] {
            #expect(try Self.yamlTarget(name, in: yml).contains("- \"Info-Setapp.plist\""), "\(name) must exclude Info-Setapp.plist")
        }
    }

    @Test("Generated project: only SaneVideoSetapp links the Setapp framework")
    func generatedProject() throws {
        let project = try Self.read("SaneVideo.xcodeproj/project.pbxproj")
        let setapp = try Self.nativeTarget(named: "SaneVideoSetapp", in: project)
        #expect(setapp.contains("/* Setapp */"))
        #expect(!setapp.contains("/* Sparkle */"))
        for name in ["SaneVideo", "SaneVideoAppStore"] {
            #expect(try !(Self.nativeTarget(named: name, in: project)).contains("Setapp"), "\(name)")
        }
        #expect(project.contains("repositoryURL = \"https://github.com/MacPaw/Setapp-framework.git\";"))
        #expect(project.contains("PRODUCT_BUNDLE_IDENTIFIER = \"com.sanevideo.app-setapp\";"))
        #expect(project.contains("name = \"Release-Setapp\";"))
    }

    @Test("Package.resolved pins Setapp 5.6.0, matching SaneHosts and SaneBar")
    func setappPinned() throws {
        let resolved = try Self.read("SaneVideo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
        let entry = try #require(resolved.range(of: "\"identity\" : \"setapp-framework\""))
        #expect(resolved[entry.upperBound...].prefix(400).contains("\"version\" : \"5.6.0\""))
    }

    @Test("SaneVideoSetapp scheme archives in Release-Setapp; the direct scheme never mentions Setapp")
    func setappScheme() throws {
        let scheme = try Self.read("SaneVideo.xcodeproj/xcshareddata/xcschemes/SaneVideoSetapp.xcscheme")
        #expect(scheme.contains("BlueprintName = \"SaneVideoSetapp\""))
        #expect(scheme.contains("<ArchiveAction\n      buildConfiguration = \"Release-Setapp\""))
        let direct = try Self.read("SaneVideo.xcodeproj/xcshareddata/xcschemes/SaneVideo.xcscheme")
        #expect(!direct.contains("Setapp"))
    }

    @Test("Setapp entitlements: the direct set, minus Sparkle's installer services, plus Setapp's")
    func setappEntitlements() throws {
        var setapp = try Self.plist("SaneVideo/SaneVideoSetapp.entitlements")
        var direct = try Self.plist("SaneVideo/SaneVideo.entitlements")
        let lookup = "com.apple.security.temporary-exception.mach-lookup.global-name"
        #expect(setapp.removeValue(forKey: lookup) as? [String] == ["com.setapp.ProvisioningService"])
        #expect(direct.removeValue(forKey: lookup) as? [String] == ["com.sanevideo.app-spki", "com.sanevideo.app-spks"])
        #expect(NSDictionary(dictionary: setapp).isEqual(to: direct))
        #expect(setapp["com.apple.security.app-sandbox"] as? Bool == true)
        #expect(setapp["com.apple.security.network.client"] as? Bool == true)
        for key in ["keychain-access-groups", "com.apple.security.application-groups", "com.apple.developer.icloud-services"] {
            #expect(setapp[key] == nil, "\(key) would need a provisioning profile")
        }
    }

    @Test("Info-Setapp.plist equals the App Store plist plus the Setapp keys")
    func setappInfoPlist() throws {
        var info = try Self.plist("SaneVideo/Info-Setapp.plist")
        let appStore = try Self.plist("SaneVideo/Info-AppStore.plist")
        #expect(info.keys.allSatisfy { !$0.hasPrefix("SU") }, "no Sparkle keys")
        #expect(info.removeValue(forKey: "SaneDistributionChannel") as? String == "setapp")
        #expect(info.removeValue(forKey: "MPSupportedArchitectures") as? [String] == ["arm64"])
        #expect(info.removeValue(forKey: "MDItemKeywords") as? [String] == [
            "screen recorder", "screen recording", "video editor", "camera recording", "captions",
            "subtitles", "remove filler words", "tutorial video", "demo video", "voiceover"
        ])
        let policy = try #require(info.removeValue(forKey: "NSUpdateSecurityPolicy") as? [String: Any])
        #expect(policy["AllowProcesses"] as? [String: [String]] == ["MEHY5QF425": ["com.setapp.DesktopClient.SetappAgent"]])
        #expect(NSDictionary(dictionary: info).isEqual(to: appStore))

        #expect(info["LSApplicationCategoryType"] as? String == "public.app-category.video")
        // macOS itself refuses to open the app on anything older and names the version it needs.
        #expect(info["LSMinimumSystemVersion"] as? String == "$(MACOSX_DEPLOYMENT_TARGET)")
        for key in ["NSCameraUsageDescription", "NSMicrophoneUsageDescription", "NSScreenCaptureUsageDescription", "NSSpeechRecognitionUsageDescription"] {
            let text = try #require(info[key] as? String, "\(key)")
            #expect(text.hasPrefix("SaneVideo "), "\(key)")
        }
        for (key, value) in info {
            if let text = value as? String {
                #expect(!text.lowercased().contains("free"), "\(key) must not say free")
            }
        }
    }

    @Test("Swift: Setapp branches drop Sparkle, Donate and licence code, and never say free")
    func swiftSources() throws {
        let app = try Self.read("SaneVideo/SaneVideoApp.swift")
        #expect(app.contains("#if !APP_STORE && !SETAPP\n    import Sparkle"))
        #expect(app.contains("LicenseService(appName: \"SaneVideo\", purchaseBackend: .setapp)"))
        #expect(app.contains("#if !APP_STORE && !SETAPP\n                CommandGroup(after: .appInfo)"))
        #expect(app.contains("SetappIntegration.showReleaseNotesIfNeeded()"))
        #expect(app.contains("freeTierTitle: OpenSourceRelease.welcomeIncludedTitle"))
        // The app unlocks every tool as the first window opens. Without this the welcome closes itself in half a second.
        #expect(app.contains("autoDismissOnPro: false"))

        let release = try Self.read("SaneVideo/Core/OpenSourceRelease.swift")
        #expect(release.contains("SetappIntegration.activate()"))
        #expect(release.contains("#if !APP_STORE && !SETAPP\n            SaneVideoDirectSupport.install()"))
        #expect(try Self.read("SaneVideo/Core/DirectDistributionSupport.swift").hasPrefix("#if !APP_STORE && !SETAPP\n"))
        #expect(try Self.read("SaneVideo/Services/Update/UpdaterService.swift").hasPrefix("#if !APP_STORE && !SETAPP\n"))

        let settings = try Self.read("SaneVideo/Views/SettingsView.swift")
        #expect(!settings.contains("#if !APP_STORE\n"), "every direct-only block must also exclude SETAPP")

        let integration = try Self.read("SaneVideo/Core/SetappIntegration.swift")
        #expect(integration.contains("#if SETAPP\n    import Setapp\n#endif"))
        #expect(integration.contains("SetappManager.shared.reportUsageEvent(.userInteraction)"))
        #expect(integration.contains("SetappManager.shared.showReleaseNotesWindowIfNeeded()"))
        #expect(integration.contains("URLProtocol.registerClass(SetappBlockedRequestProtocol.self)"))

        // A Setapp usage event on each real use: recording starts and stops, exports and shares.
        let uses: [(String, Int)] = [
            ("SaneVideo/State/AppState+Actions.swift", 2),
            ("SaneVideo/Views/Export/ExportView+Actions.swift", 3),
            ("SaneVideo/Views/MainContentView+Export.swift", 1),
            ("SaneVideo/Views/Sheets/GIFExportSheet.swift", 1)
        ]
        for (path, count) in uses {
            #expect(try Self.read(path).components(separatedBy: "SetappIntegration.reportUsage()").count - 1 == count, "\(path)")
        }

        // The owner, 17 Dec 2026: on Setapp SaneVideo is sold, so its build never calls itself free.
        // Checked on the string literals each Setapp branch compiles (the text a person can see).
        let banned = [
            "free", "donat", "sponsor", "$", "buy", "purchase", "price", "app store", "github.com/sponsors",
            "trial", "paywall", "subscription", "pay once", "one-time"
        ]
        var setappCopy = ""
        for path in Self.swiftFiles {
            for branch in Self.setappBranches(in: try Self.read(path)) {
                for literal in Self.stringLiterals(in: branch) {
                    setappCopy += literal + "\n"
                    let lower = literal.lowercased()
                    for word in banned {
                        #expect(!lower.contains(word), "\(path): Setapp text \"\(literal)\" says \"\(word)\"")
                    }
                }
            }
        }
        #expect(setappCopy.contains("Every recording and edit tool is included"))
        #expect(setappCopy.contains("Included with Setapp"))
        #expect(setappCopy.contains("Nothing locked. Every tool works from the start"))
    }

    @Test("SaneUI pin carries the Setapp-neutral onboarding and usage events off in every channel")
    func saneUIPinCarriesSetappFix() throws {
        // 574baa3: Setapp welcome pages show no price/trial/subscription text.
        // 389ec1f/0ad8f60: EventTracker is a no-op in every channel (owner, 17 Dec 2026).
        // f5b8ad9 contains both, plus the welcome wording for a free video app and the centred short pages.
        let pin = "f5b8ad9c9db1fe7bedb1eac0e8a3621ca8820153"
        #expect(try Self.read("project.yml").contains("revision: \(pin)"))
        #expect(try Self.read("SaneVideo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved").contains(pin))
    }

    @Test("The direct build keeps its wording (this bundle builds without SETAPP)")
    func directBuildUnchanged() {
        #expect(PricingTier.regular.displayPrice == "Free")
        #expect(OpenSourceRelease.welcomeIncludedTitle == "Free")
        #expect(OpenSourceRelease.welcomeIncludedPrice == "All features included")
    }

    @Test("Setapp network policy blocks pings, licence and update hosts, not model downloads")
    func networkPolicy() throws {
        #expect(SetappNetworkPolicy.blocks(URL(string: "https://dist.saneapps.com/api/event?app=sanevideo")))
        #expect(SetappNetworkPolicy.blocks(URL(string: "https://api.lemonsqueezy.com/v1/licenses/validate")))
        #expect(SetappNetworkPolicy.blocks(URL(string: "https://sanevideo.com/appcast.xml")))
        #expect(SetappNetworkPolicy.blocks(URL(string: "https://DIST.SANEVIDEO.COM/SaneVideo.zip")))
        #expect(!SetappNetworkPolicy.blocks(URL(string: "https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3")))
        #expect(!SetappNetworkPolicy.blocks(URL(string: "https://notsanevideo.com/x")))
        #expect(!SetappNetworkPolicy.blocks(nil))
        #expect(try SetappBlockedRequestProtocol.canInit(with: URLRequest(url: #require(URL(string: "https://dist.saneapps.com/api/event")))))
        #expect(try !SetappBlockedRequestProtocol.canInit(with: URLRequest(url: #require(URL(string: "https://huggingface.co/")))))
    }

    @Test("Setapp public key for SaneVideo is the real key, not the placeholder")
    func setappPublicKey() throws {
        let data = try Data(contentsOf: Self.projectRoot.appendingPathComponent("Setapp/setappPublicKey.pem"))
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(text.hasPrefix("-----BEGIN PUBLIC KEY-----"))
        #expect(!text.contains("SETAPP-PUBLIC-KEY-PLACEHOLDER"))
        #expect(data.count > 700)
    }
}
