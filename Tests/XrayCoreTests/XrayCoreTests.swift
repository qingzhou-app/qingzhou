import XCTest
@testable import XrayCore

final class XrayCoreTests: XCTestCase {

    /// 最重要的一个测试：xcframework 能加载、xray-core 能 dlopen 成功。
    /// 这测试就是「我们的链接正确性」的烟雾测试。
    func testXrayVersionIsNonEmpty() {
        let v = XrayCore.version
        XCTAssertFalse(v.isEmpty)
        XCTAssertNotEqual(v, "stub-no-libxray", "LibXray.xcframework 未被 link，请重新跑 scripts/build-libxray.sh")
    }

    /// xray-core 未启动时应当返回 false。
    func testIsRunningInitiallyFalse() {
        XCTAssertFalse(XrayCore.isRunning)
    }

    /// libXray 内置链接转 JSON：测一个简单的 trojan 链接。
    func testConvertShareLinkProducesValidJSON() throws {
        let trojanLink = "trojan://password@example.com:443?sni=example.com#test"
        let json = try XrayCore.convertShareLinks(trojanLink)
        XCTAssertFalse(json.isEmpty)

        // 解析 JSON 验证它含 outbounds
        guard let data = json.data(using: .utf8),
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            XCTFail("returned JSON is not parseable")
            return
        }
        // xray JSON 顶层应该有 outbounds 字段
        XCTAssertNotNil(obj["outbounds"])
    }

    func testWriteProtectedTempConfigSets0600AndCleanupSweepsOrphans() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("xray-temp-sec-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pingFile = try XrayCore.writeProtectedTempConfig(#"{"secret":"pw"}"#, prefix: "xray-ping", in: dir)
        let testFile = try XrayCore.writeProtectedTempConfig(#"{"secret":"pw"}"#, prefix: "xray-test", in: dir)
        let unrelated = dir.appendingPathComponent("keep-me.json")
        try Data("{}".utf8).write(to: unrelated)

        let attrs = try FileManager.default.attributesOfItem(atPath: pingFile.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o600, "临时凭据文件必须设为 0o600 仅当前用户可读写")

        let vals = try pingFile.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(vals.isExcludedFromBackup, true)

        let swept = XrayCore.cleanupTemporaryConfigs(in: dir)
        XCTAssertEqual(swept, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pingFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: testFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
    }

    func testTunnelAppGroupWriteProtectedSetsBackupExclusionAnd0600() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunnel-appgroup-sec-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let target = dir.appendingPathComponent("fakedns-map.json")
        XCTAssertTrue(TunnelAppGroup.writeProtectedUTF8(#"{"198.18.0.1":"example.com"}"#, to: target))

        let vals = try target.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(vals.isExcludedFromBackup, true)
        #if os(macOS)
        let attrs = try FileManager.default.attributesOfItem(atPath: target.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        #endif
    }
}
