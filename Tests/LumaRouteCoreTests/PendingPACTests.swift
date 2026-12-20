import Darwin
import XCTest
@testable import LumaRouteCore

final class PendingPACTests:XCTestCase {
    private let url = "http://127.0.0.1:53003/commands/pac"

    func testOnlyLoopbackPACCommandIsEligible() {
        let command = ["networksetup","-setautoproxyurl","USB Ethernet"]
        XCTAssertEqual(PendingPAC.command(command + [url])?.service,"USB Ethernet")
        XCTAssertEqual(PendingPAC.command(command + [url])?.port,53003)
        for value in ["http://127.0.0.1:80/commands/pac","http://localhost:53003/commands/pac",
                      "http://192.0.2.1:53003/commands/pac",url+"?x",url+"/",url+"#fragment"] {
            XCTAssertNil(PendingPAC.command(command + [value]))
        }
        XCTAssertNil(PendingPAC.command(command + [url,"extra"]))
        XCTAssertNil(PendingPAC.command(["networksetup","-setwebproxy","Ethernet",url]))
    }

    func testOnlyExactQueuedChangeMatches() {
        let original:[String:Any] = ["ProxyAutoConfigEnable":0,"ExceptionsList":["*.local"]]
        let writer = CoreProcessLease.Identity(pid:123,uid:501,startedSeconds:1,startedMicroseconds:1,
                                               executable:"/usr/sbin/networksetup")
        let item = PendingPAC(writer:writer,serviceID:"test",url:url,port:53003,previous:original)
        var live = original
        live["ProxyAutoConfigEnable"] = 1
        live["ProxyAutoConfigURLString"] = url
        XCTAssertTrue(item.matches(live))
        XCTAssertFalse(item.matches(original))
        for (key,value) in ["ProxyAutoConfigEnable":0,"ProxyAutoConfigURLString":url+"2","HTTPEnable":1,
                            "ExceptionsList":["*.example.org"]] as [String:Any] {
            var other = live
            other[key] = value
            XCTAssertFalse(item.matches(other))
        }
    }

    func testPortWithLiveReplacementIsProtected() throws {
        let fd = socket(AF_INET,SOCK_STREAM,0)
        XCTAssertGreaterThanOrEqual(fd,0)
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        try withUnsafeMutablePointer(to:&addr) { ptr in
            try ptr.withMemoryRebound(to:sockaddr.self,capacity:1) {
                guard Darwin.bind(fd,$0,size) == 0,listen(fd,1) == 0,getsockname(fd,$0,&size) == 0 else {
                    throw POSIXError(.EADDRNOTAVAIL)
                }
            }
        }
        XCTAssertFalse(PendingPAC.unused(UInt16(bigEndian:addr.sin_port)))
    }
}
