import Foundation

FileHandle.standardError.write("usage: ploopy-agent left|right|check|run\n".data(using: .utf8)!)
exit(64)
