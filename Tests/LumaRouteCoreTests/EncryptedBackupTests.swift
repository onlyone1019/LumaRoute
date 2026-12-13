import XCTest
@testable import LumaRouteCore

final class EncryptedBackupTests: XCTestCase {
    @MainActor func testFirstRunChoiceWithoutStateSurvivesRelaunch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = try LocalStore(root:root)
        try store.secrets.write("fixture",key:"controller-secret")
        try await store.saveChoiceAsync(group:"默认代理",node:"DIRECT")
        let restarted = try LocalStore(root:root).load()
        XCTAssertTrue(restarted.profiles.isEmpty)
        XCTAssertEqual(restarted.savedChoices["默认代理"],"DIRECT")
    }

    func testAbsentLiveStateRejectsExistingBusinessDataButAllowsFirstLaunch() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = try LocalStore(root:root)
        try store.secrets.write("fixture",key:"controller-secret")
        XCTAssertTrue(try store.load().profiles.isEmpty)
        let profile = Profile(name:"preserve",isRemote:false)
        var database = AppDatabase()
        database.profiles = [profile]
        let source = "proxies: []"
        try store.commit(database,profiles:[profile.id:source])
        let sqlite = try SQLiteDatabase(file:store.databaseURL)
        try sqlite.execute("DELETE FROM app_state")
        XCTAssertThrowsError(try store.load())
        XCTAssertEqual(try store.profileContent(profile.id),source)
        XCTAssertEqual(try sqlite.rows("SELECT id FROM profiles").count,1)
    }

    func testAbsentBackupStateIsNotAnEmptyProfileSet() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = try LocalStore(root:root)
        var db = try store.load()
        let profile = Profile(name:"keep",isRemote:false)
        db.profiles = [profile]
        db.activeProfileID = profile.id
        try store.commit(db,profiles:[profile.id:"proxies: []"])
        let backup = try store.backup(db)
        let sqlite = try SQLiteDatabase(file:backup.appendingPathComponent("lumaroute.sqlite"))
        try sqlite.execute("DELETE FROM app_state WHERE id=1")
        XCTAssertThrowsError(try store.restoreBackup(backup))
        XCTAssertEqual(try store.load().activeProfileID,profile.id)
    }

    func testInterruptedBackupWorkExcludesLiveAndOrdinaryBackups() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = try LocalStore(root:root)
        let parent = root.appendingPathComponent("backups")
        let stale = parent.appendingPathComponent(".luma-encrypt-2147483647-"+UUID().uuidString)
        let current = parent.appendingPathComponent(".luma-restore-\(getpid())-"+UUID().uuidString)
        let ordinary = parent.appendingPathComponent("auto-kept")
        let snapshot = store.privateBackupWork("snapshot")
        let abandoned = parent.appendingPathComponent(".luma-snapshot-2147483647-"+UUID().uuidString)
        let staged = try LocalStore(root:abandoned)
        try staged.save(AppDatabase())
        for url in [stale,current,ordinary,snapshot] {
            try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false)
        }
        try store.cleanInterruptedBackupWork()
        XCTAssertFalse(FileManager.default.fileExists(atPath:stale.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath:abandoned.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:snapshot.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:current.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:ordinary.path))
    }

    func testAuthenticatedEnvelope() throws {
        let password = "试🔒\u{0}word"
        let data = Data("private-node".utf8)
        let first = try EncryptedBackup.seal(data,password:password)
        let second = try EncryptedBackup.seal(data,password:password)
        XCTAssertNotEqual(first,second)
        XCTAssertEqual(try EncryptedBackup.open(first,password:password),data)
        XCTAssertThrowsError(try EncryptedBackup.open(first,password:"试🔒"))
        XCTAssertThrowsError(try EncryptedBackup.open(first.dropLast(),password:password))
        XCTAssertThrowsError(try EncryptedBackup.open(Data(),password:password))
        XCTAssertThrowsError(try EncryptedBackup.seal(data,password:""))
        for index in [0,6,10,11,28,39,first.count-1] {
            var bad = first
            bad[index] ^= 1
            XCTAssertThrowsError(try EncryptedBackup.open(bad,password:password))
        }
    }

    @MainActor func testExportAndRestore() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let storage = try LocalStore(root:root)
        let profile = Profile(name:"A",isRemote:true)
        var state = AppDatabase()
        state.activeProfileID = profile.id
        state.profiles = [profile]
        state.settings.allowLAN = true
        state.settings.lanPassword = "lan-password"
        let source = "proxies: [{name: private-node, type: socks5, server: 127.0.0.1, port: 1234}]\nrules: ['MATCH,DIRECT']"
        try storage.commit(state,profiles:[profile.id:source],subscriptionAddresses:[profile.id:"https://example.test/private"])
        try storage.secrets.write("secret",key:"controller-secret")
        let output = root.appendingPathComponent("export")
        try FileManager.default.createDirectory(at:output,withIntermediateDirectories:false)
        let file = try await storage.exportEncrypted(state,to:output,password:"correct")
        XCTAssertEqual(file.pathExtension,"lumabackup")
        XCTAssertNil(try Data(contentsOf:file).range(of:Data("private-node".utf8)))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:output.path).count,1)
        do {
            try await storage.withBackupDirectory(file,password:"wrong") { _ in XCTFail("unauthenticated snapshot") }
            XCTFail("wrong password")
        } catch {}
        XCTAssertEqual(try storage.load().settings.lanPassword,"lan-password")
        try await storage.withBackupDirectory(file,password:"correct") { folder in
            let snapshot = try LocalStore(root:folder,readOnly:true)
            XCTAssertNil(try snapshot.secrets.read("controller-secret"))
            XCTAssertNil(try snapshot.secrets.read("subscription-"+profile.id.uuidString))
            let (db, contents) = try storage.readBackup(folder)
            XCTAssertFalse(db.settings.allowLAN)
            XCTAssertTrue(db.settings.lanPassword.isEmpty)
            XCTAssertEqual(contents[profile.id],source)
            let target = try LocalStore(root:root.appendingPathComponent("other"))
            try target.commitBackup(db,profiles:contents,from:folder)
            XCTAssertEqual(try target.profileContent(profile.id),source)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:root.appendingPathComponent("backups").path),[])
        let plain = try storage.backup(state)
        try await storage.withBackupDirectory(plain,password:nil) { url in
            XCTAssertEqual(try storage.readBackup(url).1[profile.id],source)
        }
    }
}
