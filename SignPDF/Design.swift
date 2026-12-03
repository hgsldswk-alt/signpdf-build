import SwiftUI

enum Theme {
    static let blue = Color(red: 31/255, green: 78/255, blue: 156/255)
    static let gold = Color(red: 242/255, green: 177/255, blue: 52/255)
    static let mint = Color(red: 57/255, green: 181/255, blue: 138/255)
    static let paper = Color(red: 247/255, green: 245/255, blue: 240/255)
    static let ink = Color(red: 20/255, green: 36/255, blue: 60/255)
    static let muted = Color(red: 73/255, green: 91/255, blue: 112/255)
    static let tint = Color(red: 234/255, green: 240/255, blue: 249/255)
    static let warm = Color(red: 255/255, green: 241/255, blue: 212/255)
    static let fresh = Color(red: 221/255, green: 244/255, blue: 235/255)
    static let well = Color(red: 233/255, green: 237/255, blue: 241/255)
    static let darkGreen = Color(red: 23/255, green: 83/255, blue: 64/255)
    static let darkGold = Color(red: 121/255, green: 83/255, blue: 16/255)
}

enum Accent {
    case blue, gold, mint

    var background: Color {
        switch self {
        case .blue: return Theme.tint
        case .gold: return Theme.warm
        case .mint: return Theme.fresh
        }
    }

    var foreground: Color {
        switch self {
        case .blue: return Theme.blue
        case .gold: return Theme.darkGold
        case .mint: return Theme.darkGreen
        }
    }
}

extension View {
    func paperCard(radius: CGFloat = 18) -> some View {
        background(.white, in: RoundedRectangle(cornerRadius: radius))
            .overlay {
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(Theme.ink.opacity(0.08), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .shadow(color: Theme.ink.opacity(0.075), radius: 12, x: 0, y: 4)
    }
}

struct IconBadge: View {
    let symbol: String
    var accent = Accent.blue
    var size: CGFloat = 38
    var active = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(active ? .white : accent.foreground)
            .frame(width: size, height: size)
            .background(active ? Theme.blue : accent.background, in: RoundedRectangle(cornerRadius: size * 0.31))
            .accessibilityHidden(true)
    }
}

struct IconAction: View {
    let icon: String
    let title: String
    let id: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            IconBadge(symbol: icon, size: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier(id)
    }
}

struct InlineAction: View {
    let title: String
    let id: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 5)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.blue)
        .accessibilityIdentifier(id)
    }
}

struct PrimaryButton: View {
    let title: String
    var icon: String?
    let id: String
    var secondary = false
    var action: () -> Void

    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon).accessibilityHidden(true) }
                Text(title).multilineTextAlignment(.center)
            }
            .font(.headline)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(secondary ? Theme.blue : .white)
            .background(secondary ? Theme.tint : Theme.blue, in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.52)
        .accessibilityIdentifier(id)
    }
}

struct AppHeader<Leading: View, Trailing: View>: View {
    let title: String
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            leading
            Text(title)
                .font(.headline)
                .lineLimit(2)
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            trailing
        }
        .frame(minHeight: 44)
    }
}

struct Pager: View {
    let page: Int
    let total: Int
    let id: String
    var go: (Int) -> Void

    var body: some View {
        HStack(spacing: 12) {
            IconAction(icon: "chevron.left", title: L.t("page.previous"), id: id + ".previous") { go(-1) }
                .disabled(page == 0)
                .opacity(page == 0 ? 0.48 : 1)
            Text(String(format: L.t("page.position"), page + 1, total))
                .font(.footnote.monospacedDigit())
                .foregroundStyle(Theme.muted)
                .accessibilityIdentifier(id + ".position")
            IconAction(icon: "chevron.right", title: L.t("page.next"), id: id + ".next") { go(1) }
                .disabled(page + 1 >= total)
                .opacity(page + 1 >= total ? 0.48 : 1)
        }
        .frame(maxWidth: .infinity)
    }
}

struct HeroCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L.t("home.headline")).font(.title2.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                Text(L.t("home.subtitle")).font(.footnote).foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !typeSize.isAccessibilitySize {
                Image("PenSignature")
                    .resizable().scaledToFit()
                    .frame(maxWidth: 180, maxHeight: 166)
                    .accessibilityHidden(true)
            }
        }
        .padding(.leading, 17)
        .padding(.trailing, 6)
        .padding(.vertical, 10)
        .frame(minHeight: 184)
        .background(alignment: .center) {
            RoundedRectangle(cornerRadius: 18)
                .fill(LinearGradient(colors: [.white, Theme.tint], startPoint: .leading, endPoint: .trailing))
        }
        .paperCard()
    }
}

struct IconTile: View {
    let title: String
    let symbol: String
    let id: String
    var primary = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.body.weight(.semibold))
                    .frame(width: 36, height: 36)
                    .foregroundStyle(primary ? .white : Theme.darkGold)
                    .background(primary ? .white.opacity(0.16) : Theme.warm,
                                in: RoundedRectangle(cornerRadius: 11))
                    .accessibilityHidden(true)
                Text(title).font(.subheadline.weight(.bold))
                    .multilineTextAlignment(.leading)
            }
            .padding(9)
            .frame(maxWidth: .infinity, minHeight: 78)
            .foregroundStyle(primary ? .white : Theme.blue)
            .background(primary ? Theme.blue : .white, in: RoundedRectangle(cornerRadius: 16))
            .shadow(color: Theme.ink.opacity(0.075), radius: 12, x: 0, y: 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

struct StatusPill: View {
    var body: some View {
        Text(L.t("home.signed"))
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 7).padding(.vertical, 4)
            .foregroundStyle(Theme.darkGreen)
            .background(Theme.fresh, in: Capsule())
    }
}

struct EmptyIllustration: View {
    var body: some View {
        ZStack {
            IconBadge(symbol: "doc", accent: .gold, size: 26).offset(x: -17, y: 3)
            IconBadge(symbol: "doc.text", size: 36)
            IconBadge(symbol: "checkmark", accent: .mint, size: 23).offset(x: 16, y: 9)
        }
        .frame(width: 62, height: 48)
        .accessibilityHidden(true)
    }
}

struct IssueBanner: View {
    let issue: PDFIssue
    var close: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Theme.darkGold)
            Text(issue.message).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
            IconAction(icon: "xmark", title: L.t("common.close"), id: "issue.close", action: close)
        }
        .padding(.horizontal, 9)
        .background(Theme.warm, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("issue.banner")
    }
}
