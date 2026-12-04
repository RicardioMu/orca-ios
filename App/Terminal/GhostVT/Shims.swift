//
//  Shims.swift
//
//  What the files brought over from iGhostVT (MIT, OwnGoal Studio) expect
//  of the app around them, in Orca's terms.
//

import OSLog
import SwiftUI

/// iGhostVT's log, on the unified log.
enum AppLog {
    enum Category: String {
        case keyboard
        case drop
    }

    static func info(_ category: Category, _ message: @autoclosure () -> String) {
        let text = message()
        logger(category).info("\(text, privacy: .public)")
    }

    static func warning(_ category: Category, _ message: @autoclosure () -> String) {
        let text = message()
        logger(category).warning("\(text, privacy: .public)")
    }

    static func error(_ category: Category, _ message: @autoclosure () -> String) {
        let text = message()
        logger(category).error("\(text, privacy: .public)")
    }

    private static func logger(_ category: Category) -> Logger {
        Logger(subsystem: "com.thm.orcaios.terminal", category: category.rawValue)
    }
}

/// The lock a terminal can be under. Orca offers the keyboard lock only.
enum TabLock {
    case keyboard

    var badgeTitle: String {
        String(localized: "Keyboard Locked")
    }
}

extension EnvironmentValues {
    /// iGhostVT scales its interface text from a setting; Orca leaves it at 1.
    @Entry var interfaceTextScale: CGFloat = 1
}

/// iGhostVT's see-through Mac window; Orca has none.
enum WindowTranslucency {
    static let isEnabled = false
}
