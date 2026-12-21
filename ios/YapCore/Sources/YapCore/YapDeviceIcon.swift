import Foundation

// The symbol a paired computer goes by.
//
// Every paired computer has one, and it is the same one wherever that computer is shown:
// in Mac Sync and Compute, on its card in the Ambient tab, on its Live Activity on the
// Lock Screen, and in the Dynamic Island, where the symbol alone says which computer it
// is. With two or three computers paired, a name cut short to "MacBoo…" tells nobody
// which one is listening; a symbol the user chose does.
//
// The user picks from a short list (`YapDeviceIconCatalog.all`). Until they do, the symbol
// is worked out from the computer's name. What is stored and what travels in a Live
// Activity is the symbol's name, and only a name on the list is ever drawn: anything
// else reads as "not chosen".

/// One symbol a paired computer can go by, and what the picker calls it.
public struct YapDeviceIcon: Hashable, Identifiable, Sendable {
    /// An SF Symbol that exists from iOS 17, the oldest iOS Yap runs on.
    public let symbolName: String
    /// What VoiceOver reads for it in the picker, and its caption there.
    public let label: String

    public init(symbolName: String, label: String) {
        self.symbolName = symbolName
        self.label = label
    }

    public var id: String { symbolName }
}

public enum YapDeviceIconCatalog {
    /// What a computer goes by when nothing was chosen and its name says nothing.
    public static let fallbackSymbolName = "laptopcomputer"

    /// The symbols on offer, in the order the picker shows them: the computers first, then
    /// where a computer stands or what it is for. Every one is in SF Symbols 5 (iOS 17)
    /// or earlier, and reads at the size of the Dynamic Island's badge.
    public static let all: [YapDeviceIcon] = [
        YapDeviceIcon(symbolName: "laptopcomputer", label: "Laptop"),
        YapDeviceIcon(symbolName: "macbook", label: "MacBook"),
        YapDeviceIcon(symbolName: "desktopcomputer", label: "iMac"),
        YapDeviceIcon(symbolName: "macstudio", label: "Mac Studio"),
        YapDeviceIcon(symbolName: "macmini", label: "Mac mini"),
        YapDeviceIcon(symbolName: "macpro.gen3", label: "Mac Pro"),
        YapDeviceIcon(symbolName: "display", label: "Display"),
        YapDeviceIcon(symbolName: "server.rack", label: "Server"),
        YapDeviceIcon(symbolName: "house.fill", label: "Home"),
        YapDeviceIcon(symbolName: "building.2.fill", label: "Office"),
        YapDeviceIcon(symbolName: "briefcase.fill", label: "Work"),
        YapDeviceIcon(symbolName: "bolt.fill", label: "Power")
    ]

    private static let bySymbolName: [String: YapDeviceIcon] = Dictionary(
        all.map { ($0.symbolName, $0) },
        uniquingKeysWith: { first, _ in first }
    )

    /// The entry for `symbolName`, when it is on the list.
    public static func icon(for symbolName: String?) -> YapDeviceIcon? {
        guard let cleaned = symbolName?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return bySymbolName[cleaned]
    }

    /// `symbolName` when it is on the list, and `nil` for everything else: nothing, a blank,
    /// a symbol a newer Yap offers and this one does not, or text that is no symbol at all.
    public static func validated(_ symbolName: String?) -> String? {
        icon(for: symbolName)?.symbolName
    }

    /// The symbol for a computer nobody chose one for, going by what its name says it is.
    ///
    /// Whole words count, so that "Dominic's Mac" is not a Mac mini. A model identifier
    /// ("Macmini9,1", "MacBookPro18,3") may be handed in with the name. A notebook comes
    /// first: a "MacBook Pro" is not a Mac Pro.
    public static func inferredSymbolName(forName name: String) -> String {
        let words = name.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
        func has(_ word: String) -> Bool { words.contains(word) }
        func hasPrefix(_ prefix: String) -> Bool { words.contains { $0.hasPrefix(prefix) } }

        if words.contains(where: { $0.contains("macbook") }) || has("laptop") || has("notebook") {
            return "laptopcomputer"
        }
        if hasPrefix("imac") { return "desktopcomputer" }
        if has("studio") || hasPrefix("macstudio") { return "macstudio" }
        if has("mini") || hasPrefix("macmini") { return "macmini" }
        if hasPrefix("macpro") || zip(words, words.dropFirst()).contains(where: { $0 == "mac" && $1 == "pro" }) {
            return "macpro.gen3"
        }
        return fallbackSymbolName
    }

    /// The symbol to draw: the one that was chosen when it is on the list, and the one the
    /// name suggests otherwise.
    public static func resolvedSymbolName(chosen: String?, name: String) -> String {
        validated(chosen) ?? inferredSymbolName(forName: name)
    }
}

public extension YapPairedMac {
    /// The symbol this computer is drawn with, everywhere: the one the user chose, or the
    /// one its name and model suggest.
    var resolvedIconSymbolName: String {
        YapDeviceIconCatalog.resolvedSymbolName(
            chosen: iconSymbolName,
            name: "\(macName) \(capabilities?.macModel ?? "")"
        )
    }

    /// The entry of the list this computer is drawn with: what the picker marks as chosen.
    var resolvedIcon: YapDeviceIcon {
        YapDeviceIconCatalog.icon(for: resolvedIconSymbolName)
            ?? YapDeviceIcon(symbolName: YapDeviceIconCatalog.fallbackSymbolName, label: "Laptop")
    }

    /// Takes the symbol the user chose. Only one on the list is kept; anything else clears
    /// the choice, and the name decides again. Returns whether what is stored changed.
    @discardableResult
    mutating func chooseIcon(_ symbolName: String?) -> Bool {
        let next = YapDeviceIconCatalog.validated(symbolName)
        guard next != iconSymbolName else { return false }
        iconSymbolName = next
        return true
    }
}

public extension YapSyncState {
    /// The symbol of the paired computer `macID`, and of a computer known only by `name`
    /// when that id is not paired (the sample session of a debug build, a computer that
    /// was unpaired a moment ago).
    func deviceIconSymbolName(for macID: UUID, named name: String) -> String {
        macs.first { $0.id == macID }?.resolvedIconSymbolName
            ?? YapDeviceIconCatalog.inferredSymbolName(forName: name)
    }
}
