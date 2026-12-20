import XCTest
@testable import LumaRouteCore

final class LocalDiagnosticsTests:XCTestCase {
    func testRoutingConfirmationDistinguishesMissingStateFromLeaseLoss() {
        XCTAssertEqual(LocalDiagnostics.proxyConfirmation(action:"apply-routing",exclusive:true),.ok)
        XCTAssertEqual(LocalDiagnostics.proxyConfirmation(action:"apply-routing",exclusive:false),.failed)
        XCTAssertEqual(LocalDiagnostics.proxyConfirmation(action:"apply-routing",exclusive:nil),.skipped)
        for action in ["start","apply","system-proxy"] {
            XCTAssertEqual(LocalDiagnostics.proxyConfirmation(action:action,exclusive:nil),.failed)
        }
    }

    private func temporaryDirectory() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at:folder) }
        return folder
    }

    func testRestartAppendsAndFilesRemainPrivate() throws {
        let folder = temporaryDirectory()
        let path = folder.appendingPathComponent("runtime.log")
        DiagnosticFile(directory:folder).append("first")
        DiagnosticFile(directory:folder).append("second")
        let entries = try String(contentsOf:path,encoding:.utf8).split(separator:"\n")
        XCTAssertEqual(entries.count,2)
        XCTAssertTrue(entries.first?.hasSuffix(" first") == true)
        XCTAssertTrue(entries.last?.hasSuffix(" second") == true)
        let attributes = try FileManager.default.attributesOfItem(atPath:path.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int,0o600)
    }

    func testRotationOnlyRetainsLatestTwoFiles() throws {
        let folder = temporaryDirectory()
        let file = DiagnosticFile(directory:folder,limit:36)
        for item in ["first","second","third"] { file.append(item) }
        let names = try FileManager.default.contentsOfDirectory(atPath:folder.path)
        XCTAssertEqual(Set(names),["runtime.log","runtime.previous.log"])
        for (name,entry) in [("runtime.log","third"),("runtime.previous.log","second")] {
            let text = try String(contentsOf:folder.appendingPathComponent(name),encoding:.utf8)
            XCTAssertLessThanOrEqual(text.utf8.count,36)
            XCTAssertTrue(text.hasSuffix(" "+entry+"\n"))
        }
    }

    func testSymlinkAndHardlinkAreNeverWritten() throws {
        let folder = temporaryDirectory()
        let fm = FileManager.default
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        let target = folder.appendingPathComponent("untouched")
        let log = folder.appendingPathComponent("runtime.log")
        try Data("original".utf8).write(to:target)
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:target.path)
        try fm.createSymbolicLink(at:log,withDestinationURL:target)
        let file = DiagnosticFile(directory:folder)
        file.append("symlink")
        try fm.removeItem(at:log)
        try fm.linkItem(at:target,to:log)
        file.append("hardlink")
        XCTAssertEqual(try String(contentsOf:target,encoding:.utf8),"original")
    }
}
