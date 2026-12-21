import Foundation

// The expanded Dynamic Island under its header, in numbers.
//
// The system gives that region a fixed room and cuts off whatever is drawn below it,
// buttons included: on an iPhone 16 Pro, Build 9 showed three bullets of Quick Catch-Up
// there and the buttons under them lost their lower third. So how much stands over the
// buttons is not left to be found out while it is drawn. How many bullets there are and
// the most each part may take is worked out here, from the state alone. The widget draws
// that many bullets, a line each, holds each part to its height here and cuts off what
// is over, and keeps its text from growing with the text size setting, so the buttons
// are never further down than `contentBottom` says, whatever the words are and whatever
// script they are written in. And because it is plain arithmetic, the tests go through
// every state there is and show that the buttons always end above the cut.
//
// A dictation's result has no buttons and is counted the same way: each of its parts is
// given a number of lines that fit (`resultLines`), and nothing of it is cut off.

/// The expanded Dynamic Island's bottom region: what it has, and how it is spent.
public enum YapExpandedIslandLayout {
    // MARK: What the System Gives

    /// The height of the bottom region before the system cuts it off, on an iPhone 402
    /// points wide (iPhone 16 Pro, 17 Pro). Measured on a screenshot of that iPhone: the
    /// island stops growing at 160 points, the region starts 49 points down, and what is
    /// drawn there ends 147 points down, 13 above the island's lower edge. That is 98; a
    /// point of it is kept back, for a screenshot is only so sharp.
    public static let bottomRegionHeight: Double = 97

    /// The least room between the lower edge of the buttons and that cut. With the 13
    /// points below the cut, the buttons end at least 21 points above the island's edge:
    /// about what they keep from its sides.
    public static let minimumClearance: Double = 8

    // MARK: Insets and Rows

    /// Nothing: the system already leaves 9 points between the header and this region.
    public static let topInset: Double = 0
    public static let bottomInset: Double = 4
    /// Off each side: the outer buttons' round ends stay inside the island's round corners.
    public static let sideInset: Double = 6
    /// Between what is shown and the buttons under it.
    public static let spacing: Double = 6
    /// A button in the island. The Lock Screen's are 32.
    public static let buttonHeight: Double = 28

    /// One bullet of Quick Catch-Up: one line of small text.
    public static let bulletRowHeight: Double = 16
    public static let bulletSpacing: Double = 2
    /// One line of what was said.
    public static let lineHeight: Double = 18
    /// Two lines of it: the system sets them 2 points apart.
    public static let twoLineHeight: Double = 38
    /// "12 turns" and the marked moments, under what was said.
    public static let countsRowHeight: Double = 15
    public static let countsSpacing: Double = 2
    /// A meeting's waveform strip, over its one line.
    public static let meetingWaveformHeight: Double = 20
    /// A dictation's, which has no line under it.
    public static let dictationWaveformHeight: Double = 28
    /// "Finishing in 3…" under a dictation's waveform.
    public static let countdownRowHeight: Double = 15
    public static let countdownSpacing: Double = 4

    /// A paired computer's first row while its latest line shows: what it is doing.
    public static let remoteModeRowHeight: Double = 16
    /// The same row while Quick Catch-Up shows: "Catch-Up · 5m".
    public static let remoteCatchUpLabelHeight: Double = 15
    /// Between "Catch-Up · 5m" and the bullets it stands over.
    public static let remoteCatchUpLabelSpacing: Double = 3

    /// The most a dictation's result may take. It has no buttons under it, and ends 13
    /// points or more above the cut.
    public static let resultMaximumHeight: Double = 84
    /// Between the parts of a result: its title, what was said, the small print.
    public static let resultSpacing: Double = 6
    /// Under a result. More than under the buttons: the region is cut along the island's
    /// round lower corners, which a capsule's round end stays clear of and the first
    /// letters of a last line of text do not. 12 points in from the cut's side, the
    /// corner is 9 points up.
    public static let resultBottomInset: Double = 10

    // MARK: Quick Catch-Up

    /// How many bullets the island shows, each on one line.
    ///
    /// This iPhone's own session has room for three. A paired computer's has a row more
    /// over them ("Catch-Up · 5m", where this iPhone's says it in the header), so it has
    /// room for two; the Lock Screen and Yap itself show all three.
    public static func maximumBullets(for owner: YapLiveActivityOwner) -> Int {
        owner == .pairedComputer ? 2 : 3
    }

    /// The bullets the island draws, in order: the first few of `content`'s.
    public static func bullets(of content: YapLiveActivityContent, owner: YapLiveActivityOwner) -> [String] {
        guard content.showsCatchUpBullets else { return [] }
        return Array(content.catchUpBullets.prefix(maximumBullets(for: owner)))
    }

    /// `count` bullets of one line each.
    public static func bulletsHeight(count: Int) -> Double {
        guard count > 0 else { return 0 }
        return Double(count) * bulletRowHeight + Double(count - 1) * bulletSpacing
    }

    // MARK: A Dictation's Result

    /// The lines each part of a dictation's result gets in the island.
    ///
    /// A title of two lines over two lines of text and two of small print is 119 points
    /// tall, which the island does not have. So the small print is one line; what was
    /// said is two under a title of one line, and one under a title of two. A result
    /// with nothing said (a saved meeting, a failure) has two lines of small print.
    public static func resultLines(for content: YapLiveActivityContent) -> YapDictationResultLines {
        YapDictationResultLayout.lines(
            for: content,
            room: resultMaximumHeight - YapDictationResultLayout.symbolAllowance(for: content),
            spacing: resultSpacing,
            textSize: .regular
        )
    }

    /// How tall the result is at most, with those lines. Never over `resultMaximumHeight`.
    public static func resultHeight(for content: YapLiveActivityContent) -> Double {
        YapDictationResultLayout.height(of: resultLines(for: content), spacing: resultSpacing, textSize: .regular)
            + YapDictationResultLayout.symbolAllowance(for: content)
    }

    // MARK: Heights

    /// The most that what stands over the buttons may take: the bullets, the waveform, the
    /// latest line. For a paired computer's, its first row is part of it. `nil` for a
    /// dictation's result, which has no buttons: see `resultHeight`.
    public static func maximumBodyHeight(for content: YapLiveActivityContent, owner: YapLiveActivityOwner) -> Double? {
        if owner == .pairedComputer {
            if content.showsCatchUpBullets {
                let count = bullets(of: content, owner: owner).count
                return remoteCatchUpLabelHeight + remoteCatchUpLabelSpacing + bulletsHeight(count: count)
            }
            // What it is doing over one line: what it heard, the lock text, or that
            // nothing was heard.
            return remoteModeRowHeight + spacing + lineHeight
        }
        if content.mode == .completed {
            return nil
        }
        if content.showsCatchUpBullets {
            return bulletsHeight(count: bullets(of: content, owner: owner).count)
        }
        if content.mode == .dictating {
            return dictationWaveformHeight
                + (content.countdownText == nil ? 0 : countdownSpacing + countdownRowHeight)
        }
        if content.showsWaveform {
            return meetingWaveformHeight + spacing + lineHeight
        }
        // Up to two lines of what was said, and the counts under them.
        return twoLineHeight + (content.countText == nil ? 0 : countsSpacing + countsRowHeight)
    }

    /// How far below the top of the region the buttons end, at most. For a dictation's
    /// result, which has none, how far its text may reach.
    public static func contentBottom(for content: YapLiveActivityContent, owner: YapLiveActivityOwner) -> Double {
        guard let body = maximumBodyHeight(for: content, owner: owner) else {
            return topInset + resultHeight(for: content)
        }
        return topInset + body + spacing + buttonHeight
    }

    /// What is kept under the content: `bottomInset` under the buttons, more under a result.
    public static func bottomInset(for content: YapLiveActivityContent, owner: YapLiveActivityOwner) -> Double {
        maximumBodyHeight(for: content, owner: owner) == nil ? resultBottomInset : bottomInset
    }

    /// The most the region asks the system for.
    public static func regionHeight(for content: YapLiveActivityContent, owner: YapLiveActivityOwner) -> Double {
        contentBottom(for: content, owner: owner) + bottomInset(for: content, owner: owner)
    }

    /// The room left between the buttons and where the system cuts the region off, at least.
    public static func clearance(for content: YapLiveActivityContent, owner: YapLiveActivityOwner) -> Double {
        bottomRegionHeight - contentBottom(for: content, owner: owner)
    }
}
