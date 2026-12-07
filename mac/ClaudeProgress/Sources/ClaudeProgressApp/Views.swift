import SwiftUI
import ProgressCore

// The panel's SwiftUI views (spec 3.1). They only draw view models made by ProgressCore.

struct PanelActions {
    var toggleMini: @MainActor () -> Void = {}
    var openSettings: @MainActor () -> Void = {}
    var dismissNote: @MainActor (String) -> Void = { _ in }
    var dismissNewestNote: @MainActor () -> Void = {}
    var toggleShowAllNotes: @MainActor () -> Void = {}
    var clearNotes: @MainActor () -> Void = {}
    var undoClear: @MainActor () -> Void = {}
}

/// Status text that wraps only between "  ·  " phrases.
func phrases(_ s: String) -> String {
    let parts = s.components(separatedBy: nameSeparator)
    let glued = parts.map { $0.replacingOccurrences(of: " ", with: "\u{00A0}") }
    return glued.joined(separator: nameSeparator)
}

func uiFont(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    return Font.system(size: size, weight: weight).monospacedDigit()
}

func monoFont(_ size: CGFloat) -> Font {
    return Font.system(size: size, weight: .regular, design: .monospaced)
}

struct PanelView: View {
    let display: Display
    let notes: [Note]
    let mini: Bool
    let details: Bool
    let showAllNotes: Bool
    let undoAvailable: Bool
    let actions: PanelActions

    var body: some View {
        let miniBar = miniWithNotes(display, notes: notes)
        return VStack(alignment: .leading, spacing: 10) {
            HeaderRow(dot: mini ? miniBar.dot : display.header.dot,
                      title: mini ? miniBar.title : display.header.title,
                      count: mini ? miniBar.count : display.header.count,
                      mini: mini,
                      showDismiss: mini && !notes.isEmpty,
                      actions: actions)
            if mini {
                if let p = miniBar.barPct {
                    BarView(pct: p, color: Theme.color(miniBar.barTone), height: 5, opacity: miniBar.barOpacity)
                }
            } else {
                if !notes.isEmpty || undoAvailable {
                    NotesBox(notes: notes, showAll: showAllNotes, undoAvailable: undoAvailable, actions: actions)
                }
                ForEach(display.cards) { card in
                    CardView(card: card, details: details)
                }
                if details && !display.cards.isEmpty {
                    LegendView()
                }
            }
        }
        .padding(.horizontal, Theme.padH)
        .padding(.vertical, Theme.padV)
        .frame(width: mini ? Theme.miniWidth : Theme.contentWidth, alignment: .leading)
        .background(ShellBackground())
        .padding(Theme.margin)
    }
}

struct ShellBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(LinearGradient(colors: [Theme.bg1, Theme.bg2], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Theme.border, lineWidth: 1)
            )
            .shadow(color: Theme.glow, radius: 11, x: 0, y: 0)
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: { action() }) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(Theme.muted)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

struct HeaderRow: View {
    let dot: Tone
    let title: String
    let count: String
    let mini: Bool
    let showDismiss: Bool
    let actions: PanelActions

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Theme.color(dot))
                .frame(width: 9, height: 9)
            Text(title)
                .font(uiFont(13, .semibold))
                .foregroundColor(Theme.text)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 6)
            if showDismiss {
                IconButton(symbol: "xmark", help: "Dismiss note", action: actions.dismissNewestNote)
            }
            if !count.isEmpty {
                Text(count)
                    .font(uiFont(11))
                    .foregroundColor(Theme.muted)
                    .lineLimit(1)
            }
            IconButton(symbol: "gearshape", help: "Settings", action: actions.openSettings)
            IconButton(symbol: mini ? "chevron.up" : "minus", help: mini ? "Restore" : "Minimize", action: actions.toggleMini)
        }
    }
}

struct BarView: View {
    let pct: Double
    let color: Color
    let height: CGFloat
    let opacity: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: height / 2)
                    .fill(Theme.track)
                RoundedRectangle(cornerRadius: height / 2)
                    .fill(color)
                    .opacity(opacity)
                    .frame(width: CGFloat(max(0.0, min(1.0, pct / 100.0))) * geo.size.width)
                    .animation(.linear(duration: 0.5), value: pct)
            }
        }
        .frame(height: height)
    }
}

struct PulsingBar: View {
    let color: Color
    let height: CGFloat
    @State private var on = false

    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: height / 2)
                .fill(Theme.track)
            RoundedRectangle(cornerRadius: height / 2)
                .fill(color)
                .opacity(on ? 0.75 : 0.25)
        }
        .frame(height: height)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                on = true
            }
        }
    }
}

struct SegmentBar: View {
    let segments: [LaidSegment]

    var body: some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(Theme.track)
                .frame(width: Theme.barWidth, height: 12)
            ForEach(Array(segments.enumerated()), id: \.offset) { item in
                Rectangle()
                    .fill(Theme.cat(item.element.cat))
                    .frame(width: CGFloat(item.element.len), height: item.element.cat == .think ? 6 : 12)
                    .offset(x: CGFloat(item.element.x), y: item.element.cat == .think ? 3 : 0)
            }
        }
        .frame(width: Theme.barWidth, height: 12, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 5))
    }
}

struct SectionLabel: View {
    let text: String
    let right: String

    var body: some View {
        HStack {
            Text(text)
                .font(uiFont(10, .semibold))
                .foregroundColor(Theme.muted)
            Spacer()
            Text(right)
                .font(uiFont(11, .semibold))
                .foregroundColor(Theme.text)
        }
    }
}

struct StatusText: View {
    let text: String
    var color: Color = Theme.sub

    var body: some View {
        Text(phrases(text))
            .font(uiFont(11.5))
            .foregroundColor(color)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct CardView: View {
    let card: CardVM
    let details: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Circle()
                    .fill(Theme.color(card.dotTone))
                    .frame(width: 7, height: 7)
                Text(card.name)
                    .font(uiFont(11.5))
                    .foregroundColor(Theme.sub)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                Text(card.clock)
                    .font(uiFont(12.5, .semibold))
                    .foregroundColor(Theme.text)
                    .frame(minWidth: 46, alignment: .trailing)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(card.nowLabel)
                    .font(uiFont(15, .semibold))
                    .foregroundColor(Theme.color(card.nowTone))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if !card.nowDetail.isEmpty {
                    Text(card.nowDetail)
                        .font(monoFont(11.5))
                        .foregroundColor(Theme.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                SectionLabel(text: "WHOLE JOB", right: card.jobPctText)
                SegmentBar(segments: card.segments)
                StatusText(text: card.jobText)
            }
            if !card.bgRows.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    SectionLabel(text: "IN THE BACKGROUND", right: "")
                    ForEach(card.bgRows, id: \.id) { row in
                        BgRowView(row: row)
                    }
                }
            }
            if let step = card.step {
                VStack(alignment: .leading, spacing: 5) {
                    SectionLabel(text: step.header, right: step.pctText)
                    if step.pulsing {
                        PulsingBar(color: Theme.cat(step.cat), height: 7)
                    } else {
                        BarView(pct: step.pct ?? 0, color: step.paused ? Theme.sub : Theme.cat(step.cat), height: 7, opacity: 1)
                    }
                    StatusText(text: step.text)
                }
            }
            if let notice = card.notice {
                NoticeView(notice: notice)
            }
            if details && !card.activity.isEmpty {
                Rectangle()
                    .fill(Theme.divider)
                    .frame(height: 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text("ACTIVITY")
                        .font(uiFont(10, .semibold))
                        .foregroundColor(Theme.muted)
                    ForEach(Array(card.activity.enumerated()), id: \.offset) { item in
                        ActivityRowView(row: item.element)
                    }
                }
            }
        }
        .padding(.horizontal, Theme.cardPadH)
        .padding(.vertical, Theme.cardPadV)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Theme.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(card.isNeedsYou ? Theme.wait : Theme.cardBorder, lineWidth: card.isNeedsYou ? 1.5 : 1)
        )
    }
}

struct BgRowView: View {
    let row: BgRow

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(row.name)
                    .font(uiFont(11.5))
                    .foregroundColor(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                Text(row.right)
                    .font(uiFont(11))
                    .foregroundColor(Theme.muted)
                    .lineLimit(1)
            }
            BarView(pct: row.pct, color: Theme.color(row.barTone), height: 5, opacity: row.barOpacity)
            Text(row.line)
                .font(monoFont(10.5))
                .foregroundColor(Theme.muted)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

struct NoticeView: View {
    let notice: CardNotice

    var body: some View {
        let fg: Color
        let bg: Color
        switch notice.kind {
        case .estimate:
            fg = Theme.noticeText
            bg = Theme.noticeBg
        case .failure:
            fg = Theme.failText
            bg = Theme.failBg
        case .needsYou:
            fg = Theme.wait
            bg = Theme.waitBg
        }
        let text: Text = notice.bold.isEmpty
            ? Text(phrases(notice.text))
            : Text(notice.bold).fontWeight(.bold) + Text(phrases(notice.text))
        return HStack(spacing: 0) {
            text
                .font(uiFont(11.5))
                .foregroundColor(fg)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.leading, notice.kind == .needsYou ? 11 : 8)
        .padding(.trailing, 8)
        .padding(.vertical, 5)
        .background(bg)
        .overlay(alignment: .leading) {
            if notice.kind == .needsYou {
                Rectangle()
                    .fill(Theme.wait)
                    .frame(width: 3)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

struct ActivityRowView: View {
    let row: ActivityRow

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            Text(row.mark)
                .font(.system(size: row.small ? 7 : 11, weight: .semibold))
                .foregroundColor(Theme.color(row.markTone))
                .frame(width: 18, alignment: .leading)
            Text(row.text)
                .font(uiFont(11.5))
                .foregroundColor(row.live ? Theme.text : Theme.sub)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            Text(row.duration)
                .font(uiFont(11))
                .foregroundColor(Theme.muted)
                .lineLimit(1)
        }
    }
}

struct LegendView: View {
    var body: some View {
        HStack(spacing: 8) {
            ForEach(Cat.allCases, id: \.self) { c in
                HStack(spacing: 4) {
                    if c == .think {
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Theme.cat(c))
                            .frame(width: 7, height: 3)
                    } else {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Theme.cat(c))
                            .frame(width: 7, height: 7)
                    }
                    Text(c.displayName)
                        .font(uiFont(10))
                        .foregroundColor(Theme.muted)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
    }
}

struct NotesBox: View {
    let notes: [Note]
    let showAll: Bool
    let undoAvailable: Bool
    let actions: PanelActions

    var body: some View {
        let visible: [Note] = showAll ? notes : Array(notes.prefix(3))
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(visible) { note in
                NoteView(note: note, onDismiss: { actions.dismissNote(note.id) })
            }
            HStack(spacing: 12) {
                if notes.count > 3 {
                    LinkText(title: showAll ? "Show fewer" : "Show \(notes.count - 3) more", action: actions.toggleShowAllNotes)
                }
                if !notes.isEmpty {
                    LinkText(title: "Clear all", action: actions.clearNotes)
                }
                if undoAvailable && notes.isEmpty {
                    Text("Notes cleared ·")
                        .font(uiFont(11.5))
                        .foregroundColor(Theme.sub)
                    LinkText(title: "Undo", action: actions.undoClear)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

struct LinkText: View {
    let title: String
    let action: @MainActor () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: { action() }) {
            Text(title)
                .font(uiFont(11.5))
                .foregroundColor(Theme.sub)
                .underline(hover)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hover = inside
        }
    }
}

struct NoteView: View {
    let note: Note
    let onDismiss: @MainActor () -> Void

    var body: some View {
        let bar = Theme.color(note.kind.tone)
        let icon: String
        let bg: Color
        switch note.kind {
        case .done:
            icon = "checkmark"
            bg = Theme.card
        case .failed:
            icon = "exclamationmark.circle"
            bg = Theme.failBg
        case .error:
            icon = "exclamationmark.triangle"
            bg = Theme.errorNoteBg
        }
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(bar)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(note.line1)
                    .font(uiFont(12, .semibold))
                    .foregroundColor(Theme.text)
                    .lineLimit(1)
                Text(phrases(note.line2))
                    .font(uiFont(11))
                    .foregroundColor(note.kind == .failed ? Theme.failText : Theme.sub)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button(action: { onDismiss() }) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(Theme.muted)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 13)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(bg)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(bar)
                .frame(width: 3)
        }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            onDismiss()
        }
    }
}

/// Notes alone in a shell, for snapshots.
struct NotesSnapshotView: View {
    let notes: [Note]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NotesBox(notes: notes, showAll: true, undoAvailable: false, actions: PanelActions())
        }
        .padding(.horizontal, Theme.padH)
        .padding(.vertical, Theme.padV)
        .frame(width: Theme.contentWidth, alignment: .leading)
        .background(ShellBackground())
        .padding(Theme.margin)
    }
}
