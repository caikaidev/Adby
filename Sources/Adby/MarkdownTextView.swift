#if os(macOS)
import AppKit
import SwiftUI
import AdbyCore

/// Renders assistant messages with `MarkdownLite`. User messages, thoughts and
/// tool rows stay plain text so streaming markdown only touches model output.
struct MarkdownTextView: View {
    private let blocks: [MarkdownLite.Block]

    init(text: String) {
        self.blocks = MarkdownLite.parseCached(text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func blockView(_ block: MarkdownLite.Block) -> some View {
        switch block {
        case .paragraph(let inlines):
            Text(attributed(inlines))
                .font(AppFont.body)
                .lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

        case .heading(let level, let inlines):
            Text(attributed(inlines))
                .font(level == 1 ? AppFont.title2 : AppFont.headline)
                .textSelection(.enabled)
                .padding(.top, level == 1 ? 2 : 0)
                .fixedSize(horizontal: false, vertical: true)

        case .bullet(let depth, let inlines):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•")
                    .foregroundStyle(Theme.secondaryText)
                Text(attributed(inlines))
                    .font(AppFont.body)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(depth) * 16)

        case .numbered(let depth, let number, let inlines):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(number).")
                    .font(AppFont.mono)
                    .foregroundStyle(Theme.secondaryText)
                    .frame(minWidth: 22, alignment: .trailing)
                Text(attributed(inlines))
                    .font(AppFont.body)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(depth) * 16)

        case .task(let checked, let depth, let inlines):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: checked ? "checkmark.square.fill" : "square")
                    .foregroundStyle(checked ? Theme.success : Theme.secondaryText)
                Text(attributed(inlines))
                    .font(AppFont.body)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(depth) * 16)

        case .table(let header, let rows, let alignments):
            tableBlock(header: header, rows: rows, alignments: alignments)

        case .quote(let inlines):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Theme.accent.opacity(0.5))
                    .frame(width: 3)
                Text(attributed(inlines))
                    .font(AppFont.callout)
                    .foregroundStyle(Theme.secondaryText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .fixedSize(horizontal: false, vertical: true)

        case .code(let language, let text, _):
            CodeBlockView(language: language, code: text)

        case .divider:
            Divider().padding(.vertical, 2)
        }
    }

    private func tableBlock(
        header: [[MarkdownLite.Inline]],
        rows: [[[MarkdownLite.Inline]]],
        alignments: [MarkdownLite.TableAlignment]
    ) -> some View {
        let columns = header.indices.map { index in
            GridItem(
                .flexible(minimum: 80),
                alignment: tableAlignment(alignments.indices.contains(index) ? alignments[index] : .leading)
            )
        }
        return ScrollView(.horizontal, showsIndicators: false) {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 0) {
                ForEach(header.indices, id: \.self) { index in
                    tableCell(header[index], isHeader: true, alignment: columnAlignment(alignments, index))
                }
                ForEach(rows.indices, id: \.self) { rowIndex in
                    ForEach(rows[rowIndex].indices, id: \.self) { index in
                        tableCell(rows[rowIndex][index], isHeader: false, alignment: columnAlignment(alignments, index))
                    }
                }
            }
            .frame(minWidth: CGFloat(max(1, header.count)) * 120)
            .padding(2)
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.panel))
    }

    private func tableCell(
        _ inlines: [MarkdownLite.Inline],
        isHeader: Bool,
        alignment: Alignment
    ) -> some View {
        Text(attributed(inlines))
            .font(isHeader ? AppFont.caption.weight(.semibold) : AppFont.body)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: alignment)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(isHeader ? Theme.panel.opacity(0.85) : Color.clear)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func columnAlignment(_ alignments: [MarkdownLite.TableAlignment], _ index: Int) -> Alignment {
        tableAlignment(alignments.indices.contains(index) ? alignments[index] : .leading)
    }

    private func tableAlignment(_ alignment: MarkdownLite.TableAlignment) -> Alignment {
        switch alignment {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private func attributed(_ inlines: [MarkdownLite.Inline]) -> AttributedString {
        var result = AttributedString()
        for inline in inlines {
            switch inline {
            case .text(let value):
                result += AttributedString(value)
            case .bold(let value):
                var span = AttributedString(value)
                span.inlinePresentationIntent = .stronglyEmphasized
                result += span
            case .italic(let value):
                var span = AttributedString(value)
                span.inlinePresentationIntent = .emphasized
                result += span
            case .strikethrough(let value):
                var span = AttributedString(value)
                span.inlinePresentationIntent = .strikethrough
                result += span
            case .code(let value):
                var span = AttributedString(value)
                span.font = .system(size: 13, design: .monospaced)
                result += span
            case .link(let text, let url):
                var span = AttributedString(text)
                if let link = URL(string: url) { span.link = link }
                span.foregroundColor = Theme.accent
                result += span
            case .boldInlines(let children):
                var span = attributed(children)
                span.inlinePresentationIntent = .stronglyEmphasized
                result += span
            case .italicInlines(let children):
                var span = attributed(children)
                span.inlinePresentationIntent = .emphasized
                result += span
            case .strikeInlines(let children):
                var span = attributed(children)
                span.inlinePresentationIntent = .strikethrough
                result += span
            case .image(let alt, let url):
                var span = AttributedString(alt.isEmpty ? url : alt)
                if let link = URL(string: url) { span.link = link }
                span.foregroundColor = Theme.accent
                result += span
            }
        }
        return result
    }
}

private struct CodeBlockView: View {
    let language: String?
    let code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(language ?? L("Code"))
                    .font(AppFont.caption)
                    .foregroundStyle(Theme.secondaryText)
                Spacer()
                Button {
                    copy()
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 22, height: 18)
                }
                .buttonStyle(.plain)
                .foregroundStyle(copied ? Theme.success : Theme.secondaryText)
                .help(copied ? L("Copied") : L("Copy Code"))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            Divider()

            ScrollView(.horizontal, showsIndicators: false) {
                Text(code.isEmpty ? " " : code)
                    .font(AppFont.mono)
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.panel))
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
    }
}
#endif
