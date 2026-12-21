import Foundation

public extension ServiceCheck {
    func probe(via endpoint: ProbeEndpoint) async throws -> ProbeResult {
        do {
            let start = ProcessInfo.processInfo.systemUptime
            var target = url
            for hop in 0...3 {
                try Task.checkCancellation()
                let response = try await ProbeHTTP.get(target,via:endpoint)
                let next = URL(string:response.location,relativeTo:target)?.absoluteURL
                let decision = classify(http:response.status,body:response.body,location:response.location,challenge:response.challenge)
                if (300..<400).contains(response.status),decision.status == .unknown,hop < 3,
                   !response.location.isEmpty,let next,next.scheme == "https",next.host == host,
                   next.port == nil || next.port == 443,next.user == nil,next.password == nil,next != target {
                    target = next
                    continue
                }
                if let forced = endpoint.forcedGroup,let chain = response.connection?.chains,!chain.contains(forced) {
                    return .unconfirmed
                }
                let path = response.connection?.chains?.reversed().filter { endpoint.forcedGroup == nil || UUID(uuidString:$0) == nil } ?? []
                let duration = Int((ProcessInfo.processInfo.systemUptime-start)*1000)
                return ProbeResult(decision,http:response.status,milliseconds:duration,path:path,
                                   rule:endpoint.forcedGroup == nil ? response.connection?.rule : nil)
            }
            return ProbeResult(.init(.unknown,"response"))
        } catch is CancellationError { throw CancellationError() }
        catch let error as ProbeHTTP.Failure { return ProbeResult(.init(error.status,error.reason)) }
        catch { return ProbeResult(.init(.network,"transport")) }
    }
}

struct ProbeHTTP {
    struct Failure: Error {
        let status: ServiceCheck.Status
        let reason: String
    }
    let status: Int
    let location: String
    let challenge: Bool
    let body: String
    let connection: LiveConnection?

    /// Only associate a request with a live route when the local TCP port and
    /// target match a single connection observed during this exact transfer.
    static func match(_ samples:[LiveConnection],host:String,port:String) -> LiveConnection? {
        guard !port.isEmpty,port != "0" else { return nil }
        let matches = samples.filter {
            $0.metadata.host?.lowercased() == host.lowercased() && $0.metadata.sourcePort == port &&
            ["127.0.0.1","::1"].contains($0.metadata.sourceIP ?? "")
        }
        guard Set(matches.map(\.id)).count == 1 else { return nil }
        return matches.first
    }

    static func get(_ url:URL,via endpoint:ProbeEndpoint) async throws -> Self {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LumaRoute-response-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? FileManager.default.removeItem(at:directory) }
        let body = directory.appendingPathComponent("body"), header = directory.appendingPathComponent("header")
        let task = Process(),input = Pipe(),output = Pipe()
        task.executableURL = URL(fileURLWithPath:"/usr/bin/curl")
        task.arguments = ["--disable","--silent","--noproxy","","--proxy","http://127.0.0.1:\(endpoint.port)",
                          "--proto","=https","--connect-timeout","4","--max-time","10","--max-filesize","2097152",
                          "--user-agent","Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Version/18.0 Safari/605.1.15",
                          "--header","Accept-Language: en-US,en;q=0.9","--compressed","--suppress-connect-headers",
                          "--dump-header",header.path,"--output",body.path,"--write-out","%{http_code} %{local_port}","--config","-"]
        task.standardInput = input; task.standardOutput = output; task.standardError = FileHandle.nullDevice
        task.environment = ["PATH":"/usr/bin:/bin"]
        try Task.checkCancellation()
        try task.run()
        defer {
            if task.isRunning { task.terminate(); task.waitUntilExit() }
        }
        let escaped = url.absoluteString.replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:"\"",with:"\\\"")
        try input.fileHandleForWriting.write(contentsOf:Data(("url = \""+escaped+"\"\n").utf8))
        try input.fileHandleForWriting.close()
        var samples = [LiveConnection]()
        var ticks = 0
        while task.isRunning {
            try await Task.sleep(for:.milliseconds(40))
            if [0,3,10].contains(ticks),task.isRunning,let host = url.host,
               let data = try? await endpoint.api.data(["connections"],timeout:0.45),
               let snapshot = try? JSONDecoder().decode(ConnectionsResponse.self,from:data) {
                samples += (snapshot.connections ?? []).filter { $0.metadata.host == host }
            }
            ticks += 1
        }
        try Task.checkCancellation()
        switch task.terminationStatus {
        case 0: break
        case 6: throw Failure(status:.network,reason:"dns")
        case 28: throw Failure(status:.network,reason:"timeout")
        case 35,51,60: throw Failure(status:.network,reason:"tls")
        case 63: throw Failure(status:.unknown,reason:"size")
        default: throw Failure(status:.network,reason:"transport")
        }
        let parts = String(decoding:output.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self).split(separator:" ")
        guard parts.count == 2,let http = Int(parts[0]),http >= 100 else { throw Failure(status:.network,reason:"transport") }
        let headers = try String(decoding:Data(contentsOf:header).prefix(65536),as:UTF8.self)
        var location = "",challenge = false
        for line in headers.split(whereSeparator:\.isNewline) {
            let pair = line.split(separator:":",maxSplits:1)
            guard pair.count == 2 else { continue }
            if pair[0].lowercased() == "location" { location = pair[1].trimmingCharacters(in:.whitespaces) }
            if pair[0].lowercased() == "cf-mitigated",pair[1].contains("challenge") { challenge = true }
        }
        let link = match(samples,host:url.host ?? "",port:String(parts[1]))
        let file = try FileHandle(forReadingFrom:body)
        defer { try? file.close() }
        let html = String(decoding:try file.read(upToCount:2097152) ?? Data(),as:UTF8.self)
        return Self(status:http,location:location,challenge:challenge,body:html,connection:link)
    }
}
