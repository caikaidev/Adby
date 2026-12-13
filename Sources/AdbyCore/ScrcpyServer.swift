import Foundation

/// The scrcpy-server build bundled with Adby. The client protocol must match
/// this exact version: the server refuses a different version string.
public enum ScrcpyServer {
    public static let version = "4.1"
    public static let sha256 = "deacb991ed2509715160ffdc7907e47b4160eb30d1566217e9047fd5b8850cae"
    public static let resourceName = "scrcpy-server"
    /// Own file name so a user's separately installed scrcpy never shares it.
    public static let devicePath = "/data/local/tmp/adby-scrcpy-server-\(version).jar"

    /// 31-bit, as scrcpy uses, so several clients can run against one device.
    public static func randomSCID() -> UInt32 { UInt32.random(in: 1...0x7FFF_FFFF) }
    public static func socketName(scid: UInt32) -> String { "scrcpy_" + String(format: "%08x", scid) }

    /// Arguments after `adb -s <serial> shell`.
    public static func shellArguments(scid: UInt32, maxSize: Int, maxFPS: Int) -> [String] {
        ["CLASSPATH=\(devicePath)", "app_process", "/", "com.genymobile.scrcpy.Server", version,
         "scid=" + String(format: "%08x", scid), "log_level=info", "tunnel_forward=true",
         "audio=false", "control=true", "video_codec=h264", "max_size=\(maxSize)", "max_fps=\(maxFPS)",
         "clipboard_autosync=false", "cleanup=true"]
    }
}
