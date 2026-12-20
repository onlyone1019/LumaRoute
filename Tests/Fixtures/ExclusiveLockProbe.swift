import Foundation
import SystemConfiguration
import Darwin

// Only the absolute preferences file created by the isolated harness is used.
let path = CommandLine.arguments[1]
precondition(path.hasPrefix("/") && path.hasSuffix("/isolated.plist"))
let fileMode = CommandLine.arguments.contains("--file-lock")
let prefs = SCPreferencesCreate(nil,"LumaRoute-lease-test" as CFString,path as CFString)!
let fd = fileMode ? open(path,O_RDWR|O_CREAT|O_EXLOCK|O_NONBLOCK,0o600) : -1
if fileMode {
    guard fd >= 0 else { exit(errno == EWOULDBLOCK ? 2 : 3) }
} else if !SCPreferencesLock(prefs,false) {
    exit(SCError() == kSCStatusPrefsBusy ? 2 : 3)
}
if CommandLine.arguments.contains("--hold") {
    if !fileMode {
        SCPreferencesSynchronize(prefs)
        precondition(SCPreferencesSetValue(prefs,"probe" as CFString,UUID().uuidString as CFString))
        precondition(SCPreferencesCommitChanges(prefs))
    }
    FileHandle.standardOutput.write(Data([1]))
    _ = FileHandle.standardInput.readData(ofLength:1)
}
if fileMode { close(fd) }
else { precondition(SCPreferencesUnlock(prefs)) }
