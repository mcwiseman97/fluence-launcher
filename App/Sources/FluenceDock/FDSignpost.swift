import os

/// Instruments intervals for the dock's timed work, so a trace shows where hover, preview and rebuild time goes.
/// Disabled signposts cost next to nothing, so they stay in Release.
enum FDSignpost {
    static let signposter = OSSignposter(subsystem: "com.mcwiseman.FluenceLauncher", category: "dock")
}
