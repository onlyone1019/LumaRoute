import Darwin
import LumaRouteCore

// A TCP-only ephemeral port can already be in use by UDP. Probe both
// protocols outside the usual ephemeral range without touching any listener.
func fixtureMixedPort(excluding controller:Int, candidates:[Int] = (0..<100).map { _ in Int.random(in:20000..<33000) }) throws -> Int {
    for port in candidates where port != controller {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = UInt16(port).bigEndian
        let tcp = socket(AF_INET,SOCK_STREAM,0)
        guard tcp >= 0 else { throw LumaError.message("fixture TCP socket failed") }
        defer { close(tcp) }
        let udp = socket(AF_INET,SOCK_DGRAM,0)
        guard udp >= 0 else { throw LumaError.message("fixture UDP socket failed") }
        defer { close(udp) }
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let available = withUnsafePointer(to:&address) { pointer in
            pointer.withMemoryRebound(to:sockaddr.self,capacity:1) {
                Darwin.bind(tcp,$0,size) == 0 && Darwin.bind(udp,$0,size) == 0
            }
        }
        if available { return port }
    }
    throw LumaError.message("No free loopback TCP/UDP port for fixture")
}
