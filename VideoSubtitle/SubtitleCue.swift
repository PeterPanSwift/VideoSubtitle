//
//  SubtitleCue.swift
//  VideoSubtitle
//

import Foundation

/// 一則字幕：起訖時間（秒）與顯示文字。
struct SubtitleCue: Identifiable, Equatable {
    let id: Int
    let start: TimeInterval
    let end: TimeInterval
    let text: String

    func contains(_ time: TimeInterval) -> Bool {
        time >= start && time <= end
    }
}
