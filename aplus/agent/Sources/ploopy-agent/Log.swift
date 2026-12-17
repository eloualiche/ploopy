import Foundation

/// "HH:mm:ss message" on stderr (launchd sends it to ~/Library/Logs/ploopy-rex-leds.log).
func log(_ s: String) {
    var t = time(nil)
    var tm = tm()
    localtime_r(&t, &tm)
    let line = String(format: "%02d:%02d:%02d %@\n", tm.tm_hour, tm.tm_min, tm.tm_sec, s)
    FileHandle.standardError.write(Data(line.utf8))
}
