//  Log.swift - minimal logger for the native shell.
//  SLIM-CHANGES: the renderer keeps its own winston-compatible logger
//  (see node-shim.js); this one is only for shell-level messages.
//
//  Copyright (c) 2026 SlimNaotu contributors.

import Foundation
import os

enum SlimLog {
    private static let logger = Logger(subsystem: "org.naotu.slimnaotu", category: "shell")

    static func info(_ msg: String) {
        logger.info("\(msg, privacy: .public)")
    }
    static func warn(_ msg: String) {
        logger.warning("\(msg, privacy: .public)")
    }
    static func error(_ msg: String) {
        logger.error("\(msg, privacy: .public)")
    }
}
