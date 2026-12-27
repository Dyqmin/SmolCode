/// Why a Session's process couldn't be started at all.
enum LaunchError: Error, CustomStringConvertible {
    case claudeNotFound, unknownCwd
    var description: String {
        switch self {
        case .claudeNotFound: "The claude command wasn't found (checked PATH, ~/.local/bin, /opt/homebrew/bin, /usr/local/bin)."
        case .unknownCwd: "This Session's folder isn't known yet."
        }
    }
}
