import Foundation
import XCTest

final class SourceSafetyTests: XCTestCase {
    func testSourcesContainNoExternalInputOrLaunchMechanism() throws {
        let sources = try sourceFiles()
        var forbidden: [String] = []
        forbidden.append("__MIKU_" + "KEYSTROKE__")
        forbidden.append("CG" + "EventPost")
        forbidden.append("CG" + "PostKeyboardEvent")
        forbidden.append("IOHID" + "PostEvent")
        forbidden.append("NS" + "AppleScript")
        forbidden.append("NS" + "Workspace")
        forbidden.append("open" + "URL")
        forbidden.append("osa" + "script")
        forbidden.append("Terminal" + ".app")
        forbidden.append("send" + "-keys")
        forbidden.append("send" + "Keys")
        forbidden.append("AXUI" + "Element")
        forbidden.append("addGlobalMonitor" + "ForEvents")

        for source in sources {
            for symbol in forbidden {
                XCTAssertFalse(
                    source.contents.contains(symbol),
                    "Forbidden external-input symbol \(symbol) in \(source.url.path)"
                )
            }
        }
    }

    func testSourcesContainOnlyOneDescriptorWriteSiteAndItIsThePTY() throws {
        let writeCall = ["Darwin", ".write("].joined()
        let sites = try sourceFiles().filter { $0.contents.contains(writeCall) }

        XCTAssertEqual(sites.count, 1)
        XCTAssertEqual(sites.first?.url.lastPathComponent, "PTYProcess.swift")
    }

    func testPresentationSourcesHaveNoDemoControlsOrSecondWindowScene() throws {
        let combined = try sourceFiles().map(\.contents).joined(separator: "\n")
        let forbidden = [
            ["Interaction ", "Preview"].joined(),
            ["Re", "play"].joined(),
            ["Type a ", "command"].joined(),
            ["Search ", "output"].joined(),
            ["Window", "Group"].joined()
        ]

        for value in forbidden {
            XCTAssertFalse(combined.contains(value), "Forbidden presentation surface: \(value)")
        }
        XCTAssertEqual(combined.components(separatedBy: "MikuPanel(").count - 1, 1)
    }

    func testTextFieldsAreLimitedToTheAgentComposerAndTerminalSearch() throws {
        let fieldSources = try sourceFiles().filter { $0.contents.contains("Text" + "Field(") }

        XCTAssertEqual(
            Set(fieldSources.map(\.url.lastPathComponent)),
            ["AgentWorkspaceView.swift", "TerminalSearchOverlay.swift"]
        )
    }

    private func sourceFiles() throws -> [(url: URL, contents: String)] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let sourceRoot = root.appendingPathComponent("Sources", isDirectory: true)
        let enumerator = try XCTUnwrap(
            FileManager.default.enumerator(
                at: sourceRoot,
                includingPropertiesForKeys: nil
            )
        )
        return try enumerator.compactMap { item in
            guard let url = item as? URL, url.pathExtension == "swift" else { return nil }
            return (url, try String(contentsOf: url, encoding: .utf8))
        }
    }
}
