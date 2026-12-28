import Foundation
import XCTest

final class WebsiteBuildTests: XCTestCase {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // QingzhouAppTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    private let expectedHTMLPages: [String] = [
        "index.html",
        "docs.html",
        "PRIVACY.html",
        "why-qingzhou.html",
        "proxied-latency.html",
        "BUILD.html",
        "USAGE.html",
        "CONTRIBUTING.html",
        "ARCHITECTURE.html",
        "SPLIT-EXIT.html",
        "NODE-SCORING.html",
        "NODE-SELECTION.html",
        "SELECTION-REPLAY.html",
        "FAILOVER.html",
        "DNS.html",
        "IPV6.html",
        "QUIC.html",
        "DOMAIN-TRAFFIC.html",
        "IOS-LOGS.html",
    ]

    private let expectedSiteAssets: [String] = [
        "docs/site/font.css",
        "docs/site/OFL.txt",
        "docs/site/menu.css",
        "docs/site/menu.js",
        "docs/site/site.css",
        "docs/site/site.js",
    ]

    func testBuildSiteSelfTestAndCheckPass() throws {
        try runProcess(executable: "/usr/bin/python3", arguments: ["scripts/build-site.py", "--self-test"])
        try runProcess(executable: "/usr/bin/python3", arguments: ["scripts/build-site.py", "--check"])
    }

    func testAllPublicPagesAndSharedAssetsExist() throws {
        let fm = FileManager.default
        for page in expectedHTMLPages {
            let url = repoRoot.appendingPathComponent("docs/\(page)")
            XCTAssertTrue(fm.fileExists(atPath: url.path), "Missing generated page: docs/\(page)")
        }
        for rel in expectedSiteAssets {
            let url = repoRoot.appendingPathComponent(rel)
            XCTAssertTrue(fm.fileExists(atPath: url.path), "Missing shared site asset: \(rel)")
        }
    }

    func testJekyllConfigExcludesRoadmapAndDropsCayman() throws {
        let cfgURL = repoRoot.appendingPathComponent("docs/_config.yml")
        let cfg = try String(contentsOf: cfgURL, encoding: .utf8)
        XCTAssertFalse(cfg.contains("jekyll-theme-cayman"), "docs/_config.yml must drop jekyll-theme-cayman")
        XCTAssertTrue(cfg.contains("ROADMAP.md"), "docs/_config.yml must exclude internal ROADMAP.md")
    }

    func testZeroBrokenInternalLinksAndAnchorsAcrossAllPages() throws {
        let docsDir = repoRoot.appendingPathComponent("docs")
        let idRegex = try NSRegularExpression(pattern: #"\bid="([^"]+)""#)
        let refRegex = try NSRegularExpression(pattern: #"\b(?:href|src)="([^"]+)""#)

        var idsByPage: [String: Set<String>] = [:]
        var htmlByPage: [String: String] = [:]

        for page in expectedHTMLPages {
            let url = docsDir.appendingPathComponent(page)
            let html = try String(contentsOf: url, encoding: .utf8)
            htmlByPage[page] = html
            let ns = html as NSString
            var ids = Set<String>()
            for match in idRegex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
                ids.insert(ns.substring(with: match.range(at: 1)))
            }
            idsByPage[page] = ids
        }

        var broken: [String] = []
        let fm = FileManager.default

        for page in expectedHTMLPages {
            guard let html = htmlByPage[page] else { continue }
            let ns = html as NSString
            for match in refRegex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
                let raw = ns.substring(with: match.range(at: 1))
                if raw.isEmpty ||
                    raw.hasPrefix("http://") ||
                    raw.hasPrefix("https://") ||
                    raw.hasPrefix("mailto:") ||
                    raw.hasPrefix("data:") ||
                    raw.hasPrefix("tel:") ||
                    raw.hasPrefix("javascript:") {
                    continue
                }
                let decoded = raw.removingPercentEncoding ?? raw
                let parts = decoded.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
                let pathPart = String(parts[0])
                let anchorPart = parts.count > 1 ? String(parts[1]) : nil

                let targetPage: String
                if pathPart.isEmpty {
                    targetPage = page
                } else {
                    let targetURL = docsDir.appendingPathComponent(pathPart).standardizedFileURL
                    if !fm.fileExists(atPath: targetURL.path) {
                        broken.append("\(page) -> missing file: \(raw)")
                        continue
                    }
                    targetPage = targetURL.lastPathComponent
                }

                if let anchor = anchorPart, !anchor.isEmpty, targetPage.hasSuffix(".html") {
                    if let targetIDs = idsByPage[targetPage], !targetIDs.contains(anchor) {
                        broken.append("\(page) -> missing anchor #\(anchor) in \(targetPage)")
                    }
                }
            }
        }

        XCTAssertTrue(broken.isEmpty, "Broken local links/anchors found:\n" + broken.joined(separator: "\n"))
    }

    func testAppIconsAndLaunchLogoIntegrity() throws {
        // iOS 1024x1024 opaque sRGB
        let iosIcon = repoRoot.appendingPathComponent("Apps/iOS/Resources/Assets.xcassets/AppIcon.appiconset/icon_1024.png")
        let iosInfo = try sipsInfo(for: iosIcon)
        XCTAssertEqual(iosInfo["pixelWidth"], "1024")
        XCTAssertEqual(iosInfo["pixelHeight"], "1024")
        XCTAssertEqual(iosInfo["hasAlpha"], "no", "iOS App Store icon must NOT contain an alpha channel")

        // macOS 10 icon sizes from Contents.json
        let macDir = repoRoot.appendingPathComponent("Apps/macOS/Resources/Assets.xcassets/AppIcon.appiconset")
        let macSpecs: [(String, String)] = [
            ("icon_16.png", "16"), ("icon_16@2x.png", "32"),
            ("icon_32.png", "32"), ("icon_32@2x.png", "64"),
            ("icon_128.png", "128"), ("icon_128@2x.png", "256"),
            ("icon_256.png", "256"), ("icon_256@2x.png", "512"),
            ("icon_512.png", "512"), ("icon_512@2x.png", "1024"),
        ]
        for (name, dim) in macSpecs {
            let info = try sipsInfo(for: macDir.appendingPathComponent(name))
            XCTAssertEqual(info["pixelWidth"], dim, "macOS \(name) width mismatch")
            XCTAssertEqual(info["pixelHeight"], dim, "macOS \(name) height mismatch")
        }

        // LaunchLogo 1x / 2x / 3x
        let launchDir = repoRoot.appendingPathComponent("Apps/iOS/Resources/Assets.xcassets/LaunchLogo.imageset")
        let launchSpecs: [(String, String, String)] = [
            ("launch-logo.png", "220", "280"),
            ("launch-logo@2x.png", "440", "560"),
            ("launch-logo@3x.png", "660", "840"),
        ]
        for (name, w, h) in launchSpecs {
            let info = try sipsInfo(for: launchDir.appendingPathComponent(name))
            XCTAssertEqual(info["pixelWidth"], w, "LaunchLogo \(name) width mismatch")
            XCTAssertEqual(info["pixelHeight"], h, "LaunchLogo \(name) height mismatch")
        }
    }

    private func sipsInfo(for fileURL: URL) throws -> [String: String] {
        let out = try runProcess(
            executable: "/usr/bin/sips",
            arguments: ["-g", "pixelWidth", "-g", "pixelHeight", "-g", "hasAlpha", fileURL.path]
        )
        var map: [String: String] = [:]
        for line in out.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2 {
                map[parts[0].trimmingCharacters(in: .whitespaces)] =
                    parts[1].trimmingCharacters(in: .whitespaces)
            }
        }
        return map
    }

    @discardableResult
    private func runProcess(executable: String, arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.currentDirectoryURL = repoRoot
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()
        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
        let stderr = String(data: stderrData, encoding: .utf8) ?? ""
        XCTAssertEqual(
            process.terminationStatus,
            0,
            "Command failed: \(executable) \(arguments.joined(separator: " "))\nstdout:\n\(stdout)\nstderr:\n\(stderr)"
        )
        return stdout
    }
}
