import Foundation

/// Resolves the `agy` CLI executable path from `PATH` and common installation directories.
public enum AgyExecutableLocator {
    /// Common fallback locations checked after `PATH` entries.
    public static func commonPaths(homeDirectory: String) -> [String] {
        let normalizedHome = homeDirectory.hasSuffix("/")
            ? String(homeDirectory.dropLast())
            : homeDirectory
        return [
            "\(normalizedHome)/.local/bin/agy",
            "\(normalizedHome)/.antigravity/bin/agy",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            "/usr/bin/agy",
        ]
    }

    /// Returns the first executable `agy` path found in `PATH`, falling back to common locations.
    /// Returns `nil` if no executable binary is found.
    public static func resolve(
        environment: [String: String],
        homeDirectory: String,
        isExecutable: (String) -> Bool
    ) -> String? {
        var seen: Set<String> = []
        var candidates: [String] = []

        if let pathValue = environment["PATH"], !pathValue.isEmpty {
            for rawDir in pathValue.split(separator: ":") {
                let dir = expandTilde(String(rawDir), homeDirectory: homeDirectory)
                guard !dir.isEmpty else { continue }
                let trimmed = dir.hasSuffix("/") && dir != "/" ? String(dir.dropLast()) : dir
                let candidate = trimmed == "/" ? "/agy" : "\(trimmed)/agy"
                if seen.insert(candidate).inserted {
                    candidates.append(candidate)
                }
            }
        }

        for candidate in commonPaths(homeDirectory: homeDirectory) {
            if seen.insert(candidate).inserted {
                candidates.append(candidate)
            }
        }

        return candidates.first(where: isExecutable)
    }

    private static func expandTilde(_ path: String, homeDirectory: String) -> String {
        let normalizedHome = homeDirectory.hasSuffix("/")
            ? String(homeDirectory.dropLast())
            : homeDirectory
        if path == "~" {
            return normalizedHome
        }
        if path.hasPrefix("~/") {
            return normalizedHome + String(path.dropFirst())
        }
        return path
    }
}
