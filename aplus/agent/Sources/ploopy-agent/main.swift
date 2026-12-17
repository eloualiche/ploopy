import Foundation
import PloopyCore

func usage() -> Never {
    FileHandle.standardError.write(Data("usage: ploopy-agent left|right|check|run\n".utf8))
    exit(64)
}

let args = Array(CommandLine.arguments.dropFirst())
switch args {
case ["check"]:
    print("post-event access: \(EventPoster.canPost() ? "yes" : "no")")
    print("active space: \(SpaceSwitcher.activeSpace())")
case ["left"], ["right"]:
    let before = SpaceSwitcher.activeSpace()
    let finished = DispatchSemaphore(value: 0)
    SpaceSwitcher.swipe(right: args == ["right"], on: DispatchQueue(label: "swipe")) { finished.signal() }
    finished.wait()
    Thread.sleep(forTimeInterval: 0.9)
    print("space \(before) -> \(SpaceSwitcher.activeSpace())")
case ["run"]:
    usage()  // Task 5
default:
    usage()
}
