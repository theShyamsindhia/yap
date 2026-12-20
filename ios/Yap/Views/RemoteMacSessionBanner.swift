import SwiftUI
import YapCore

/// A session a paired Mac is running right now: Ambient Listening, or a meeting it is
/// recording. What `RemoteMacSessionBanner` shows.
///
/// Nothing in this build produces one yet. Whatever follows the Mac's sessions hands them
/// to `YapAppModel.setRemoteMacSession`, and gives `remoteMacCommandHandler` a way to send
/// the card's buttons back to that Mac.
struct YapRemoteMacSession: Equatable, Identifiable {
    enum Kind: String, Equatable {
        case ambient
        case meeting
    }

    /// How this iPhone is reaching the Mac.
    enum Transport: String, Equatable {
        case localNetwork
        case tailscale

        var systemImage: String {
            switch self {
            case .localNetwork: return "wifi"
            case .tailscale: return "network"
            }
        }

        var label: String {
            switch self {
            case .localNetwork: return "Wi-Fi"
            case .tailscale: return "Tailscale"
            }
        }
    }

    var macID: UUID
    var macName: String
    var kind: Kind
    /// When the session began on the Mac.
    var startedAt: Date
    /// Seconds recorded up to `asOf`. The clock stands still while `isPaused`.
    var elapsed: TimeInterval
    /// When `elapsed` was true.
    var asOf: Date
    var isPaused: Bool = false
    var transport: Transport = .localNetwork
    /// The last thing the Mac heard, for the two-line preview.
    var latestLine: String? = nil

    var id: UUID { macID }

    var isMeeting: Bool {
        kind == .meeting
    }

    /// "Recording Meeting", "Ambient Listening", or that it is paused.
    var activityLabel: String {
        if isPaused { return isMeeting ? "Meeting Paused" : "Ambient Paused" }
        return isMeeting ? "Recording Meeting" : "Ambient Listening"
    }

    /// "Mac Studio · Recording Meeting".
    var title: String {
        "\(macName) · \(activityLabel)"
    }

    /// Seconds recorded by `now`.
    func elapsed(at now: Date) -> TimeInterval {
        isPaused ? elapsed : max(0, elapsed + now.timeIntervalSince(asOf))
    }
}

/// What the card's buttons ask the Mac to do.
enum YapRemoteMacCommand: String, Equatable {
    case markMoment
    case promoteToMeeting
    case pause
    case resume
}

/// "14:22", "1:02:07".
enum YapElapsedFormat {
    static func clock(_ seconds: TimeInterval) -> String {
        let whole = Int(max(0, seconds))
        let hours = whole / 3600
        let minutes = (whole % 3600) / 60
        let secs = whole % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }
}

/// The card at the top of the Ambient tab while a paired Mac is listening or recording:
/// which Mac, what it is doing, for how long, the last line it heard, and, when there is a
/// way to reach it, its controls.
///
/// A plain list row: no colored background. The dot is red for a meeting and the accent
/// for Ambient; nothing else on it has a color.
struct RemoteMacSessionBanner: View {
    let session: YapRemoteMacSession
    var privacyLockEnabled: Bool = false
    /// Whether this Mac's session is also shown as a Live Activity here.
    var isMirrored: Bool = false
    /// `nil`: the session is shown and nothing can be sent to the Mac.
    var onCommand: ((YapRemoteMacCommand) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPulsing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            preview
            if onCommand != nil {
                actions
            }
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("ambient_remote_mac_card")
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(session.isMeeting ? YapTheme.recording : YapTheme.accent)
                .frame(width: 8, height: 8)
                .opacity(session.isPaused ? 0.35 : (isPulsing ? 0.35 : 1))
                .animation(
                    session.isPaused || reduceMotion
                        ? nil
                        : .easeInOut(duration: 0.9).repeatForever(autoreverses: true),
                    value: isPulsing
                )
                .onAppear { isPulsing = true }
                .accessibilityHidden(true)

            Image(systemName: YapMacSymbol.name(forName: session.macName))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            // The Mac's name over what it is doing, so neither is cut short beside the clock.
            VStack(alignment: .leading, spacing: 1) {
                Text(session.macName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(YapTheme.textPrimary)
                    .lineLimit(1)
                Text(session.activityLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            HStack(spacing: 4) {
                // Ticks once a second, and not at all while the Mac is paused.
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(YapElapsedFormat.clock(session.elapsed(at: context.date)))
                        .monospacedDigit()
                }
                Image(systemName: session.transport.systemImage)
                    .imageScale(.small)
                    .accessibilityLabel(session.transport.label)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(session.title)
    }

    // MARK: - Last Line

    @ViewBuilder
    private var preview: some View {
        if privacyLockEnabled {
            Label("Hidden by Privacy Lock", systemImage: "lock.fill")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else if let line = session.latestLine, !line.isEmpty {
            Text(line)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("ambient_remote_mac_line")
        }
    }

    // MARK: - Controls

    private var actions: some View {
        HStack(spacing: 8) {
            pill("Mark Moment", systemImage: "bookmark", command: .markMoment)
            if session.isMeeting {
                pill(
                    session.isPaused ? "Resume" : "Pause",
                    systemImage: session.isPaused ? "play.fill" : "pause.fill",
                    command: session.isPaused ? .resume : .pause
                )
            } else {
                pill("Promote to Meeting", systemImage: "record.circle", command: .promoteToMeeting)
            }
            Spacer(minLength: 0)
            if isMirrored {
                Text("Mirrored")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Mirrored as a Live Activity")
            }
        }
    }

    private func pill(_ title: String, systemImage: String, command: YapRemoteMacCommand) -> some View {
        Button {
            onCommand?(command)
        } label: {
            Label(title, systemImage: systemImage)
                .font(.footnote.weight(.medium))
                .lineLimit(1)
                .foregroundStyle(YapTheme.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(uiColor: .secondarySystemFill), in: Capsule())
        }
        // Plain, so each pill takes its own tap instead of the whole row.
        .buttonStyle(.plain)
        .accessibilityIdentifier("ambient_remote_mac_\(command.rawValue)")
    }
}
