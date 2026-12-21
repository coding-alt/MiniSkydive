import AppKit
import Foundation
import SwiftUI

/// Core identifiers and defaults shared across MiniSkydiveKit and MiniSkydiveApp.
public enum MiniSkydiveConstants {
    public static let appName = "MiniSkydive"
    public static let clientName = "MiniSkydive.app/1.0"
    /// Tag attached to `kCGEventSourceUserData` on every synthetic input event so our global
    /// keyboard monitor distinguishes agent actions from physical user input.
    public static let syntheticEventTag: Int64 = 0x05C7_D1FE
    public static let escapeKeyCode: UInt16 = 53
}

/// Kept as concise alias for Metal ink shortcut monitor.
enum Keys {
    static let escapeKeyCode: UInt16 = MiniSkydiveConstants.escapeKeyCode
}

/// Kept as concise alias for Metal ink shortcut monitor.
enum MiniSkydive {
    static let eventTag: Int64 = MiniSkydiveConstants.syntheticEventTag
}

// MARK: - Connection & Agent Phase

public enum ConnectionStatus: String, Equatable, Sendable {
    case offline
    case connecting
    case connected
    case unreachable
}

public enum AgentPhase: String, Equatable, Sendable {
    case idle
    case listening
    case working
    case paused
    case error

    public var displayTitle: String {
        switch self {
        case .idle: return "空闲"
        case .listening: return "聆听中"
        case .working: return "工作中"
        case .paused: return "已暂停"
        case .error: return "出错"
        }
    }
}

public struct DisplayDescriptor: Codable, Equatable, Sendable {
    public let id: Int
    public let width: Int
    public let height: Int
    public let scale: Double

    public init(id: Int, width: Int, height: Int, scale: Double) {
        self.id = id
        self.width = width
        self.height = height
        self.scale = scale
    }
}

public struct TaskRecord: Identifiable, Equatable, Sendable, Codable {
    public let id: String
    public var title: String
    public var state: String // "active" | "done" | "stopped"
    public var notes: [String]
    public var updatedAt: Date
    /// Final user-facing answer/summary delivered during this task.
    public var reply: String?
    /// Why the task did not finish successfully (step limit, paused, error, stopped).
    public var failureReason: String?
    /// Absolute path of a screen snapshot captured when the task finished.
    public var snapshotPath: String?

    public init(
        id: String,
        title: String,
        state: String,
        notes: [String] = [],
        updatedAt: Date = Date(),
        reply: String? = nil,
        failureReason: String? = nil,
        snapshotPath: String? = nil
    ) {
        self.id = id
        self.title = title
        self.state = state
        self.notes = notes
        self.updatedAt = updatedAt
        self.reply = reply
        self.failureReason = failureReason
        self.snapshotPath = snapshotPath
    }

    public var isActive: Bool { state == "active" }
}

public struct LiveBubble: Equatable, Sendable {
    public let id: UUID
    public let text: String
    public let isTranscript: Bool
    public let isFinal: Bool
    public let usesScreenCaption: Bool

    public init(
        id: UUID = UUID(),
        text: String,
        isTranscript: Bool = false,
        isFinal: Bool = true,
        usesScreenCaption: Bool = false
    ) {
        self.id = id
        self.text = text
        self.isTranscript = isTranscript
        self.isFinal = isFinal
        self.usesScreenCaption = usesScreenCaption
    }
}

// MARK: - Ink Palette & Overlay Tool Types

public enum InkToolKind: String, CaseIterable, Equatable, Sendable {
    case pen
    case marker
}

public enum InkPalette {
    public static let names: [String] = [
        "coral", "amber", "sky", "mint", "violet", "white", "ink",
    ]

    public static func color(_ rawName: String?) -> NSColor {
        let name = (rawName ?? "coral").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if name.first == "#", name.count == 7, let hex = UInt32(name.dropFirst(), radix: 16) {
            return NSColor(hex: hex)
        }
        switch name {
        case "coral": return NSColor(hex: 0xFF685C)
        case "amber", "yellow", "gold": return NSColor(hex: 0xFFD451)
        case "sky", "blue", "cyan", "teal": return NSColor(hex: 0x45B8FF)
        case "mint", "green", "emerald", "lime": return NSColor(hex: 0x43DCA4)
        case "violet", "purple", "indigo": return NSColor(hex: 0xAC8BFF)
        case "white", "cream": return .white
        case "ink", "black", "navy": return NSColor(hex: 0x162235)
        case "gray", "grey", "silver": return NSColor(hex: 0x94A3B8)
        case "red", "crimson", "maroon": return NSColor(hex: 0xFF4149)
        case "pink", "rose", "magenta": return NSColor(hex: 0xFF78AE)
        case "orange", "peach": return NSColor(hex: 0xFF923F)
        case "brown", "chocolate", "tan", "beige": return NSColor(hex: 0xA16207)
        default: return NSColor(hex: 0xFF685C)
        }
    }

    public static func swiftUIColor(_ rawName: String?) -> Color {
        Color(nsColor: color(rawName))
    }
}

public extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1.0) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        self.init(srgbRed: r, green: g, blue: b, alpha: alpha)
    }
}

public struct InkDrawInstruction: Equatable, Sendable {
    public let shape: String
    public let color: String?
    public let ttlMs: Int?
    public let text: String?
    public let points: [[Double]]
    public let normPoints: [[Double]]
    public let frameWidth: Double
    public let frameHeight: Double
    public let width: Double?
    public let x: Double?
    public let y: Double?
    public let nx: Double?
    public let ny: Double?
    public let bg: Bool

    public init(
        shape: String,
        color: String? = nil,
        ttlMs: Int? = nil,
        text: String? = nil,
        points: [[Double]] = [],
        normPoints: [[Double]] = [],
        frameWidth: Double = 0,
        frameHeight: Double = 0,
        width: Double? = nil,
        x: Double? = nil,
        y: Double? = nil,
        nx: Double? = nil,
        ny: Double? = nil,
        bg: Bool = true
    ) {
        self.shape = shape
        self.color = color
        self.ttlMs = ttlMs
        self.text = text
        self.points = points
        self.normPoints = normPoints
        self.frameWidth = frameWidth
        self.frameHeight = frameHeight
        self.width = width
        self.x = x
        self.y = y
        self.nx = nx
        self.ny = ny
        self.bg = bg
    }
}
