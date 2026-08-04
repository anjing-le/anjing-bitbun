import Foundation

struct SemanticVersion: Hashable, Sendable, Comparable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int
    let prerelease: [String]

    init(major: Int, minor: Int, patch: Int, prerelease: [String] = []) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
    }

    init?(_ tag: String) {
        guard tag.first == "v" else { return nil }
        let value = String(tag.dropFirst())
        let parts = value.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard let core = parts.first else { return nil }

        let numbers = core.split(separator: ".", omittingEmptySubsequences: false)
        guard numbers.count == 3,
              let major = Self.parseNumber(numbers[0]),
              let minor = Self.parseNumber(numbers[1]),
              let patch = Self.parseNumber(numbers[2]) else { return nil }

        var prerelease: [String] = []
        if parts.count == 2 {
            prerelease = parts[1].split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard !prerelease.isEmpty,
                  prerelease.allSatisfy(Self.isValidPrereleaseIdentifier) else { return nil }
        }

        self.init(major: major, minor: minor, patch: patch, prerelease: prerelease)
    }

    var description: String {
        let core = "\(major).\(minor).\(patch)"
        return prerelease.isEmpty ? core : "\(core)-\(prerelease.joined(separator: "."))"
    }

    var tagName: String { "v\(description)" }
    var isPrerelease: Bool { !prerelease.isEmpty }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        let lhsCore = [lhs.major, lhs.minor, lhs.patch]
        let rhsCore = [rhs.major, rhs.minor, rhs.patch]
        if lhsCore != rhsCore {
            return lhsCore.lexicographicallyPrecedes(rhsCore)
        }

        if lhs.prerelease.isEmpty { return false }
        if rhs.prerelease.isEmpty { return true }

        for (left, right) in zip(lhs.prerelease, rhs.prerelease) where left != right {
            let leftNumeric = Self.isNumeric(left)
            let rightNumeric = Self.isNumeric(right)
            if leftNumeric && rightNumeric {
                if left.count != right.count { return left.count < right.count }
                return left < right
            }
            if leftNumeric != rightNumeric { return leftNumeric }
            return left < right
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }

    private static func parseNumber(_ value: Substring) -> Int? {
        guard !value.isEmpty,
              value.utf8.allSatisfy({ (48...57).contains($0) }),
              value == "0" || value.first != "0" else { return nil }
        return Int(value)
    }

    private static func isValidPrereleaseIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty,
              value.utf8.allSatisfy({ byte in
                  (48...57).contains(byte)
                      || (65...90).contains(byte)
                      || (97...122).contains(byte)
                      || byte == 45
              }) else { return false }
        return !isNumeric(value) || value == "0" || value.first != "0"
    }

    private static func isNumeric(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (48...57).contains($0) }
    }
}

struct ReleaseAsset: Hashable, Sendable {
    let id: Int64
    let name: String
    let byteCount: Int64
    let sha256: String
    let downloadURL: URL
}

struct AppRelease: Identifiable, Hashable, Sendable {
    let id: Int64
    let version: SemanticVersion
    let publishedAt: Date?
    let isPrerelease: Bool
    let releasePageURL: URL
    let asset: ReleaseAsset
}

extension Bundle {
    var semanticVersion: SemanticVersion {
        let value = object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return SemanticVersion("v\(value ?? "0.0.0")")
            ?? SemanticVersion(major: 0, minor: 0, patch: 0)
    }
}
