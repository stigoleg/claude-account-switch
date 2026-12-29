import XCTest

@testable import ClaudeProfileSwitcherCore

final class ClaudeCodeRunnerTests: XCTestCase {
    func testAuthStatusUsesProfileSpecificConfigDirectory() async throws {
        let (root, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let executable = root.appendingPathComponent("claude")
        let script = """
            #!/bin/sh
            if [ "$1" = "auth" ] && [ "$2" = "status" ]; then
              printf '{"loggedIn":true,"authMethod":"claude.ai","apiProvider":"%s"}' "$CLAUDE_CONFIG_DIR"
              exit 0
            fi
            printf '%s' "$CLAUDE_CONFIG_DIR" > "$(dirname "$0")/logout-config"
            exit 0
            """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let config = root.appendingPathComponent("Profile With Spaces/cli")
        let runner = ClaudeCodeRunner(candidates: [executable], timeout: 10)

        let status = try await runner.authStatus(configDirectory: config)
        XCTAssertTrue(status.loggedIn)
        XCTAssertEqual(status.apiProvider, config.path)

        try await runner.logout(configDirectory: config)
        XCTAssertEqual(
            try String(contentsOf: root.appendingPathComponent("logout-config"), encoding: .utf8),
            config.path)
    }

    func testAuthStatusTerminatesHungClaudeProcess() async throws {
        let (root, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let executable = root.appendingPathComponent("claude")
        try "#!/bin/sh\nexec /bin/sleep 30\n".write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let runner = ClaudeCodeRunner(candidates: [executable], timeout: 0.1)

        do {
            _ = try await runner.authStatus(configDirectory: root.appendingPathComponent("profile"))
            XCTFail("expected timeout")
        } catch let error as ClaudeCodeRunnerError {
            XCTAssertEqual(error, .timedOut)
        }
    }

    /// Every start like this one tidies the plugins, and must not reach the user's.
    func testAskingForUsageLeavesTheProfileAlone() async throws {
        let (root, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let claude = try makeClaude(
            #"printf '%s\n' "$CLAUDE_CONFIG_DIR" "$CLAUDE_CODE_PLUGIN_CACHE_DIR" "$(pwd -P)" "#
                + #""$DISABLE_AUTOUPDATER" "$@""#,
            in: root)
        let runner = ClaudeCodeRunner(candidates: [claude], timeout: 10)
        let output = try await runner.usageReport(configDirectory: root)
        let lines = String(decoding: output, as: UTF8.self).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines[0], root.path)
        let plugins = URL(fileURLWithPath: lines[1]).resolvingSymlinksInPath().path
        XCTAssertFalse(plugins.hasPrefix(root.resolvingSymlinksInPath().path))
        XCTAssertEqual(URL(fileURLWithPath: lines[2]).resolvingSymlinksInPath().path, plugins)
        XCTAssertEqual(lines[3], "1")
        // Without it, Claude Code deletes old sessions when it runs for some seconds.
        XCTAssertEqual(lines[try XCTUnwrap(lines.firstIndex(of: "--settings")) + 1], #"{"cleanupPeriodDays":3650}"#)
        for argument in ["-p", "--safe-mode", "--no-session-persistence", "/usage"] {
            XCTAssertTrue(lines.contains(argument), argument)
        }
    }

    func testEnterpriseSpendUsesAControlRequestWithoutAPrompt() async throws {
        let (root, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        try #"""
        {"oauthAccount":{"accountUuid":"a","organizationType":"claude_enterprise","seatTier":"enterprise_usage_based"}}
        """#.write(to: root.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)
        let claude = try makeClaude(#"printf '%s\n' "$CLAUDE_CONFIG_DIR" "$@"; cat"#, in: root)
        let output = try await ClaudeCodeRunner(candidates: [claude]).usageReport(configDirectory: root)
        let lines = String(decoding: output, as: UTF8.self).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.first, root.path)
        XCTAssertFalse(lines.contains("/usage"))
        for argument in ["-p", "--safe-mode", "--no-session-persistence", "--input-format", "--output-format"] {
            XCTAssertTrue(lines.contains(argument), argument)
        }
        let message = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(lines.last).utf8)) as? [String: Any])
        XCTAssertEqual(message["type"] as? String, "control_request")
        XCTAssertEqual(message["request_id"] as? String, "usage")
        let request = try XCTUnwrap(message["request"] as? [String: Any])
        XCTAssertEqual(request["subtype"] as? String, "get_usage")
        XCTAssertEqual(request["skip_behaviors"] as? Bool, true)
    }

    private func makeClaude(_ script: String, in root: URL) throws -> URL {
        let executable = root.appendingPathComponent("claude")
        try ("#!/bin/sh\n" + script + "\n").write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return executable
    }

    /// `claude auth status` exits with 1 when signed out.
    func testSignedOutStatusIsReadDespiteExitCodeOne() async throws {
        let (root, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let claude = try makeClaude(#"echo '{"loggedIn":false,"authMethod":"none"}'; exit 1"#, in: root)

        let status = try await ClaudeCodeRunner(candidates: [claude], timeout: 10).authStatus(configDirectory: root)
        XCTAssertFalse(status.loggedIn)
    }

    func testFailureWithoutJSONIsStillAnError() async throws {
        let (root, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let claude = try makeClaude("echo broken >&2; exit 3", in: root)
        do {
            _ = try await ClaudeCodeRunner(candidates: [claude], timeout: 10).authStatus(configDirectory: root)
            XCTFail("expected failure")
        } catch let error as ClaudeCodeRunnerError {
            XCTAssertEqual(error, .failed(3, "broken"))
        }
    }

    func testOutputLargerThanThePipeBufferDoesNotHang() async throws {
        let (root, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let claude = try makeClaude(
            "head -c 300000 /dev/zero | tr '\\0' x >&2; head -c 300000 /dev/zero | tr '\\0' y", in: root)

        let output = try await Subprocess.runInBackground(claude, [], timeout: 20)
        XCTAssertFalse(output.timedOut)
        XCTAssertEqual(output.stdout.count, 300_000)
        XCTAssertEqual(output.stderr.count, 300_000)
    }

    func testBackgroundChildHoldingThePipeDoesNotHang() async throws {
        let (root, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let claude = try makeClaude("sleep 5 & echo done", in: root)
        let started = Date()
        let output = try await Subprocess.runInBackground(claude, [], timeout: 20)
        XCTAssertEqual(output.stdout, Data("done\n".utf8))
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
    }
}
