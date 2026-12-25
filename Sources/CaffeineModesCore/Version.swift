import Foundation

public enum AmphetamineGeneration: Int, Sendable {
    case five = 5
    case six = 6

    public init?(version: String?) {
        guard let first = version?.split(separator: ".").first,
              let number = Int(first) else { return nil }
        self.init(rawValue: number)
    }
}

public enum VersionSupport {
    public static let minimumAmphetamineVersion = "5.3.2"

    public static func isSupported(_ version: String?) -> Bool {
        guard let version, AmphetamineGeneration(version: version) != nil else { return false }
        return version.compare(
            minimumAmphetamineVersion,
            options: .numeric
        ) != .orderedAscending
    }
}
