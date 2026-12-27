import AppKit
import FitVaultCore
import FitVaultMCP
import GarminPersonalAPI
import SwiftUI

struct ApprovalView: View {
    static let width: CGFloat = 360
    static let settleTime: TimeInterval = 0.5
    static let queryHeight: CGFloat = 120
    static let itemsHeight: CGFloat = 320

    let desk: ApprovalDesk
    let confirm: (ApprovalQuestion) async -> Bool
    let resize: (CGFloat) -> Void

    @State private var changedAt = Date()
    @State private var showsQuery = false
    @State private var confirming = false
    @State private var itemsHeight: CGFloat = 0

    var questions: [ApprovalQuestion] {
        ApprovalQuestion.questions(desk.pending)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let question = questions.first {
                card(question, others: questions.count - 1)
            }
        }
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            resize(height)
        }
        .onChange(of: questions.first?.ids, initial: true) {
            changedAt = Date()
        }
        .onChange(of: questions.first?.id) {
            showsQuery = false
        }
    }

    func card(_ question: ApprovalQuestion, others: Int) -> some View {
        let text = AccessText(today: .today())
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                icon(question.caller)
                VStack(alignment: .leading, spacing: 3) {
                    Text("FitVault")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("Allow \(question.caller.name) to \(question.headline(text))?")
                        .font(.system(size: 14, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    if let includes = question.includes(text) {
                        Text(includes)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            items(question.items(text))
            if !question.queries.isEmpty {
                queries(question.queries)
            }
            if !question.callIsWaiting {
                Text("The app stopped waiting. Answer here, then tell it to try again.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            buttons(question)
            if others > 0 {
                Text(others == 1 ? "1 more question after this one" : "\(others) more questions after this one")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(.regularMaterial, in: shape)
        .overlay {
            shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
        }
    }

    var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
    }

    func icon(_ caller: Caller) -> some View {
        let image = caller.application.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSApp.applicationIconImage ?? NSImage()
        return Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .frame(width: 40, height: 40)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    func items(_ items: [ApprovalQuestion.Item]) -> some View {
        if !items.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(items.indices, id: \.self) { index in
                        item(items[index])
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    itemsHeight = height
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(max(itemsHeight, 1), Self.itemsHeight))
            .padding(10)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    func item(_ item: ApprovalQuestion.Item) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let title = item.title {
                Text(title)
                    .fontWeight(.semibold)
            }
            ForEach(item.lines.indices, id: \.self) { index in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(verbatim: item.lines[index].text)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail = item.lines[index].detail {
                        Spacer(minLength: 0)
                        Text(detail)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .font(.system(size: 12))
    }

    func queries(_ queries: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                showsQuery.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: showsQuery ? "chevron.down" : "chevron.right")
                        .imageScale(.small)
                        .frame(width: 10)
                        .accessibilityHidden(true)
                    Text(queries.count == 1 ? "Show the query" : "Show the \(queries.count) queries")
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            if showsQuery {
                ScrollView {
                    Text(verbatim: queries.joined(separator: "\n\n"))
                        .font(.system(size: 11, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(height: Self.queryHeight)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .font(.system(size: 12))
    }

    func buttons(_ question: ApprovalQuestion) -> some View {
        HStack(spacing: 8) {
            if let longer = question.longer(desk.period) {
                Menu {
                    Button(longer.limited) {
                        answer(question, .allowLonger)
                    }
                    Button(longer.always) {
                        answer(question, .allowAlways)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("Allow longer")
                        Image(systemName: "chevron.down")
                            .imageScale(.small)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .fixedSize()
            }
            Spacer(minLength: 0)
            Button("Don't allow") {
                answer(question, .refuse)
            }
            Button("Allow") {
                answer(question, .allow)
            }
            .buttonStyle(AnswerButtonStyle(isProminent: true))
            .help(question.isChange || desk.period == .everyTime ? "Allows only this" : "Lasts \(desk.period.title)")
        }
        .buttonStyle(AnswerButtonStyle(isProminent: false))
        .font(.system(size: 13))
        .disabled(confirming)
    }

    func answer(_ question: ApprovalQuestion, _ choice: ApprovalChoice) {
        guard Date().timeIntervalSince(changedAt) >= Self.settleTime else {
            return
        }
        guard choice != .refuse else {
            desk.answer(question.ids, with: choice)
            return
        }
        confirming = true
        Task {
            if await confirm(question) {
                desk.answer(question.ids, with: choice)
            }
            confirming = false
        }
    }
}

private struct AnswerButtonStyle: ButtonStyle {
    @Environment(\.colorSchemeContrast) private var contrast

    let isProminent: Bool

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        configuration.label
            .fontWeight(isProminent ? .semibold : .regular)
            .foregroundStyle(isProminent ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, 14)
            .frame(minWidth: 72, minHeight: 28)
            .background(isProminent ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.primary.opacity(0.1)), in: shape)
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(Color.primary.opacity(0.5))
                }
            }
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(shape)
    }
}
