enum GhosttyIntentError: Error, CustomLocalizedStringResourceConvertible {
    case appUnavailable
    case surfaceNotFound
    case permissionDenied
    case inputPaused

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .appUnavailable: "The PaneJet app isn't properly initialized."
        case .surfaceNotFound: "The terminal no longer exists."
        case .permissionDenied: "PaneJet doesn't allow Shortcuts."
        case .inputPaused: "Terminal input is paused for a file drop."
        }
    }
}
