import HuddleCore
import SwiftUI

extension Color {
    static let bubbleBlue = Color(red: 0.04, green: 0.52, blue: 1.0)
    static let bubbleGreen = Color(red: 0.20, green: 0.78, blue: 0.35)
}

struct Card<Content: View>: View {
    var title: String?
    var systemImage: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                Label {
                    Text(title).font(.headline)
                } icon: {
                    if let systemImage { Image(systemName: systemImage).foregroundStyle(.tint) }
                }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator.opacity(0.5)))
    }
}

/// Blue / green / RCS dot with a word.
struct BubbleBadge: View {
    let service: Service?
    var compact = false

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            if !compact { Text(label).font(.caption).foregroundStyle(.secondary) }
        }
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(compact ? "" : label)
        .accessibilityHidden(compact)
    }

    var color: Color {
        switch service {
        case .iMessage: return .bubbleBlue
        case .sms, .rcs: return .bubbleGreen
        case nil: return .gray.opacity(0.5)
        }
    }
    var label: String {
        switch service {
        case .iMessage: return "Blue"
        case .sms: return "Green"
        case .rcs: return "Green · RCS"
        case nil: return "Not sure yet"
        }
    }
    var help: String {
        switch service {
        case .iMessage: return "iPhone — sent as iMessage straight from your Mac"
        case .sms: return "Android or no iMessage — sent as a text through your iPhone"
        case .rcs: return "Android with RCS — sent through your iPhone with delivery receipts"
        case nil: return "No history yet — Huddle tries iMessage, then a text if that doesn't work"
        }
    }
}

struct StatusChip: View {
    let status: SendStatus

    var body: some View {
        HStack(spacing: 4) {
            if status == .sending || status == .checking {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: icon).accessibilityHidden(true)
            }
            Text(status == .checking ? "Sent · watching" : status.label)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 8).padding(.vertical, 3)
        .foregroundStyle(color)
        .background(color.opacity(0.13), in: Capsule())
    }

    var icon: String {
        switch status {
        case .queued: return "clock"
        case .sending, .checking: return "paperplane"
        case .retrying: return "arrow.clockwise"
        case .delivered: return "checkmark.circle.fill"
        case .sent: return "checkmark"
        case .needsAttention: return "exclamationmark.triangle.fill"
        case .checkPhone: return "iphone"
        case .skipped: return "minus.circle"
        case .cancelled: return "xmark.circle"
        case .onIPhone: return "iphone.and.arrow.forward"
        }
    }
    var color: Color {
        switch status {
        case .queued, .skipped, .cancelled: return .secondary
        case .sending, .checking: return .blue
        case .retrying: return .orange
        case .delivered, .sent: return .green
        case .needsAttention: return .red
        case .checkPhone: return .orange
        case .onIPhone: return .purple
        }
    }
}

/// "1 text · 142 / 160" with a fix button when curly quotes push it over.
struct SegmentMeter: View {
    let text: String
    var onFix: (() -> Void)?

    var body: some View {
        // Huddle straightens curly quotes when sending, so measure what will actually go out.
        let info = SMSText.analyze(SMSText.straighten(text))
        HStack(spacing: 8) {
            Image(systemName: info.segments <= 1 ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(info.segments <= 1 ? .green : .orange)
            Text(info.segments <= 1 ? "Fits in 1 text" : "Arrives as \(info.segments) texts on Android")
                .font(.caption.weight(.medium))
            Text("\(info.units) / \(info.segments <= 1 ? info.singleLimit : info.perSegmentLimit * info.segments)")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            if info.encoding == .ucs2 {
                Text("Emoji or special symbols shrink the limit to 70")
                    .font(.caption).foregroundStyle(.secondary)
            } else if SMSText.hasFixableCharacters(text) {
                Text("Curly quotes are straightened automatically").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// A message bubble preview.
struct Bubble: View {
    let text: String
    let blue: Bool

    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(blue ? .white : .white)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(blue ? Color.bubbleBlue : Color.bubbleGreen, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .frame(maxWidth: 300, alignment: .trailing)
            .textSelection(.enabled)
    }
}

struct StatTile: View {
    let value: Int
    let label: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(value)").font(.title2.weight(.semibold).monospacedDigit()).foregroundStyle(color)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(minWidth: 70, alignment: .leading)
    }
}

struct BannerView: View {
    let text: String
    var tone: Color = .blue
    var onClose: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle.fill").foregroundStyle(tone)
            Text(text).font(.callout).lineLimit(4).frame(maxWidth: .infinity, alignment: .leading)
            Spacer()
            Button { onClose() } label: { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(.secondary)
                .help("Dismiss").accessibilityLabel("Dismiss")
        }
        .padding(12)
        .background(tone.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct EmptyHint: View {
    let systemImage: String
    let title: String
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage).font(.system(size: 34)).foregroundStyle(.tertiary)
            Text(title).font(.title3.weight(.semibold))
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
            if let actionTitle, let action { Button(actionTitle, action: action).buttonStyle(.link).padding(.top, 4) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }
}
