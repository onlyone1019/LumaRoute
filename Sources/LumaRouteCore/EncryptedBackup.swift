import CommonCrypto
import CryptoKit
import Foundation

/// v1 is one authenticated SQLite snapshot. The fixed, authenticated header is
/// magic, version, PBKDF2 iteration count (big endian), salt, and GCM nonce.
public enum EncryptedBackup {
    public static let fileExtension = "lumabackup"
    private static let magic = Data("LUMABK".utf8)
    private static let rounds: UInt32 = 600_000
    private static let saltSize = 16
    private static let nonceSize = 12
    private static let tagSize = 16
    private static let prefix = magic + [1] + withUnsafeBytes(of:rounds.bigEndian) { Data($0) }
    // Bound unauthenticated input before allocating ciphertext or deriving a key.
    static let maxPayload = 512 * 1024 * 1024

    private static func key(_ password: String, salt: Data) throws -> SymmetricKey {
        guard !password.isEmpty else { throw LumaError.message(L10n.t("backup.password_required")) }
        var bytes = Array(password.utf8CString)
        var output = [UInt8](repeating:0,count:32)
        defer {
            bytes.withUnsafeMutableBytes { _ = memset_s($0.baseAddress!, $0.count, 0, $0.count) }
            output.withUnsafeMutableBytes { _ = memset_s($0.baseAddress!, $0.count, 0, $0.count) }
        }
        let length = bytes.count - 1
        let status = salt.withUnsafeBytes { raw in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), &bytes, length,
                                  raw.bindMemory(to:UInt8.self).baseAddress, salt.count,
                                  CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds, &output, 32)
        }
        guard status == kCCSuccess else { throw LumaError.message(L10n.t("backup.key_error")) }
        return SymmetricKey(data:output)
    }

    static func seal(_ data: Data, password: String) throws -> Data {
        guard data.count <= maxPayload else { throw LumaError.message(L10n.t("backup.size")) }
        var random = SystemRandomNumberGenerator()
        let salt = Data((0..<saltSize).map { _ in UInt8.random(in:.min ... .max,using:&random) })
        let nonce = AES.GCM.Nonce()
        let header = prefix + salt + Data(nonce)
        let box = try AES.GCM.seal(data,using:key(password,salt:salt),nonce:nonce,authenticating:header)
        return header + box.ciphertext + box.tag
    }

    static func open(_ data: Data, password: String) throws -> Data {
        let headerSize = prefix.count + saltSize + nonceSize
        guard data.count > headerSize+tagSize,data.count <= maxPayload+headerSize+tagSize,
              data.starts(with:prefix) else { throw LumaError.message(L10n.t("backup.invalid")) }
        let header = data.prefix(headerSize)
        let salt = Data(header.dropFirst(prefix.count).prefix(saltSize))
        let secret = try key(password,salt:salt)
        do {
            let nonce = try AES.GCM.Nonce(data:header.suffix(nonceSize))
            let box = try AES.GCM.SealedBox(nonce:nonce,ciphertext:data.dropFirst(headerSize).dropLast(tagSize),tag:data.suffix(tagSize))
            return try AES.GCM.open(box,using:secret,authenticating:header)
        } catch { throw LumaError.message(L10n.t("backup.authentication")) }
    }

    static func read(_ file: URL, limit: Int) throws -> Data {
        let values = try file.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey,.isSymbolicLinkKey])
        guard values.isRegularFile == true,values.isSymbolicLink != true,let size = values.fileSize,
              size <= limit else { throw LumaError.message(L10n.t("backup.size")) }
        let reader = try FileHandle(forReadingFrom:file)
        defer { try? reader.close() }
        guard let bytes = try reader.read(upToCount:size+1),bytes.count == size else {
            throw LumaError.message(L10n.t("backup.invalid"))
        }
        return bytes
    }
}

extension LocalStore {
    func privateBackupWork(_ kind: String) -> URL {
        root.appendingPathComponent("backups/.luma-\(kind)-\(getpid())-\(UUID().uuidString)")
    }

    /// Only process-owned private work directories are eligible for cleanup.
    /// Never remove another live instance's in-progress export or restore.
    public func cleanInterruptedBackupWork() throws {
        let parent = root.appendingPathComponent("backups")
        let files = try FileManager.default.contentsOfDirectory(at:parent,includingPropertiesForKeys:[.isSymbolicLinkKey,.isDirectoryKey])
        for file in files {
            let parts = file.lastPathComponent.split(separator:"-",maxSplits:3)
            guard parts.count == 4,parts[0] == ".luma",["encrypt","restore","snapshot"].contains(parts[1]),
                  let pid = Int32(parts[2]),pid > 0,UUID(uuidString:String(parts[3])) != nil,
                  kill(pid,0) == -1,errno == ESRCH else { continue }
            let values = try file.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            guard values.isDirectory == true,values.isSymbolicLink == false else { continue }
            try FileManager.default.removeItem(at:file)
        }
    }

    public func exportEncrypted(_ database: AppDatabase, to directory: URL, password: String) async throws -> URL {
        let folder = privateBackupWork("encrypt")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? FileManager.default.removeItem(at:folder) }
        let snapshot = try await backupAsync(database,destinationDirectory:folder)
        try Task.checkCancellation()
        let result = Task.detached(priority:.userInitiated) {
            let payload = try EncryptedBackup.read(snapshot.appendingPathComponent("lumaroute.sqlite"),limit:EncryptedBackup.maxPayload)
            let sealed = try EncryptedBackup.seal(payload,password:password)
            try Task.checkCancellation()
            let id = UUID().uuidString
            let partial = directory.appendingPathComponent(".pending-"+id)
            let name = "LumaRoute-\(Int(Date().timeIntervalSince1970))-\(id.prefix(8))"
            let destination = directory.appendingPathComponent(name).appendingPathExtension(EncryptedBackup.fileExtension)
            try sealed.write(to:partial,options:.withoutOverwriting)
            defer { try? FileManager.default.removeItem(at:partial) }
            let written = try EncryptedBackup.read(partial,limit:sealed.count)
            guard try EncryptedBackup.open(written,password:password) == payload else {
                throw LumaError.message(L10n.t("backup.invalid"))
            }
            try Task.checkCancellation()
            try FileManager.default.moveItem(at:partial,to:destination)
            return destination
        }
        return try await withTaskCancellationHandler { try await result.value } onCancel: { result.cancel() }
    }

    /// The decrypted snapshot never leaves the application's private directory.
    @MainActor public func withBackupDirectory<T>(_ url: URL, password: String?,
        operation: @MainActor (URL) async throws -> T) async throws -> T {
        guard let password else { return try await operation(url) }
        let folder = privateBackupWork("restore")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? FileManager.default.removeItem(at:folder) }
        try await Task.detached(priority:.userInitiated) {
            let data = try EncryptedBackup.read(url,limit:EncryptedBackup.maxPayload+128)
            let plaintext = try EncryptedBackup.open(data,password:password)
            let file = folder.appendingPathComponent("lumaroute.sqlite")
            try plaintext.write(to:file,options:.withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
        }.value
        try Task.checkCancellation()
        return try await operation(folder)
    }
}
