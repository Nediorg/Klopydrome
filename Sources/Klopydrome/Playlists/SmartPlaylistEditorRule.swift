import SwiftUI
import NavidromeClient

struct RuleRow: View {
    @ObservedObject var node: QueryNode
    let model: QueryEditorModel
    @Environment(AppState.self) private var app
    @State private var hovering = false
    @State private var numericDraft: String?
    @State private var rangeDrafts: [Int: String] = [:]

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal")
                .font(.caption)
                .foregroundStyle(.secondary)
                .opacity(hovering ? 0.8 : 0.25)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
                .draggable(QueryDrag(nodeID: node.id))
                .accessibilityLabel("Move Rule".localized)
                .accessibilityAddTraits(.isButton)

            fieldPicker
            opPicker
            valueEditor

            Button {
                withAnimation(Motion.spring(Motion.expand)) {
                    model.remove(node.id)
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.red)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Delete Rule".localized)
            .accessibilityLabel("Delete Rule".localized)
        }
        .padding(.vertical, 2)
        .hoverFill(fill: Color.primary.opacity(0.05), cornerRadius: 6)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Duplicate".localized) { duplicate() }
            Button("Delete".localized, role: .destructive) {
                withAnimation(Motion.spring(Motion.expand)) { model.remove(node.id) }
            }
        }
    }

    private var current: QueryRule { node.rule ?? .empty }

    private func duplicate() {
        withAnimation(Motion.spring(Motion.expand)) {
            model.duplicate(node.id)
        }
    }

    private var fieldPicker: some View {
        let fields = current.field == .custom
            ? QueryField.editableCases + [.custom]
            : QueryField.editableCases
        return Picker("Field".localized, selection: fieldBinding) {
            ForEach(fields) { field in
                let title = field == .custom ? (current.customField ?? field.label.localized) : field.label.localized
                Text(title).tag(field)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .frame(width: 156)
    }

    private var fieldBinding: Binding<QueryField> {
        Binding(
            get: { current.field },
            set: { newField in
                let allowed = newField.allowedOperators
                let keepsOp = allowed.contains(current.op)
                let resolved = keepsOp ? current.op : allowed.first ?? .contains
                let value = Self.defaultValue(for: newField, op: resolved)
                let custom = newField == .custom ? current.customField : nil
                node.kind = .rule(QueryRule(field: newField, op: resolved, value: value, customField: custom))
            }
        )
    }

    private var opPicker: some View {
        Picker("Operator".localized, selection: opBinding) {
            ForEach(current.field.allowedOperators, id: \.self) { option in Text(option.label.localized).tag(option) }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .frame(width: 148)
    }

    private var opBinding: Binding<QueryOperator> {
        Binding(
            get: { current.op },
            set: { newOp in
                let value = Self.normalizedValue(current.value, for: current.field, op: newOp)
                node.kind = .rule(QueryRule(
                    field: current.field,
                    op: newOp,
                    value: value,
                    customField: current.customField
                ))
            }
        )
    }

    private var valueEditor: some View {
        Group {
            if current.field == .playlistID {
                playlistMenu
            } else if current.op.expectsBoolean || current.field.isBoolean {
                Toggle((current.op.expectsBoolean ? "Mark" : "Favorites").localized, isOn: booleanBinding)
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .frame(width: 170, alignment: .leading)
            } else if current.op == .inTheRange {
                rangeEditor
            } else if current.op.expectsDays {
                TextField("Value".localized, text: daysTextBinding)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 120)
                    .monospacedDigit()
            } else if current.field == .genre {
                genrePicker
            } else if current.field.isNumeric {
                TextField("Value".localized, text: numericTextBinding)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 120)
                    .monospacedDigit()
            } else {
                TextField("Value".localized, text: textBinding)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 170)
            }
        }
    }

    private var rangeEditor: some View {
        HStack(spacing: 4) {
            rangeField(0, placeholder: "from".localized)
            Text("—").foregroundStyle(.secondary)
            rangeField(1, placeholder: "to".localized)
        }
    }

    private func rangeField(_ index: Int, placeholder: String) -> some View {
        TextField(placeholder, text: rangeTextBinding(index))
            .textFieldStyle(.roundedBorder)
            .frame(width: 84)
            .monospacedDigit()
    }

    private func rangeTextBinding(_ index: Int) -> Binding<String> {
        Binding(
            get: {
                if current.field.isNumeric, let draft = rangeDrafts[index] {
                    return draft
                }
                guard let range = current.value.range, range.indices.contains(index) else { return "" }
                return range[index].displayText
            },
            set: { newValue in
                var range = current.value.range ?? [.number(0), .number(0)]
                let trimmed = newValue.trimmingCharacters(in: .whitespaces)
                let value: JSONValue
                if current.field.isNumeric {
                    let sanitized = Self.sanitizedSignedDecimal(trimmed)
                    rangeDrafts[index] = sanitized
                    if let parsed = Double(sanitized) {
                        value = .number(parsed)
                    } else {
                        return
                    }
                } else {
                    rangeDrafts.removeValue(forKey: index)
                    value = .string(trimmed)
                }
                while range.count <= index { range.append(.number(0)) }
                range[index] = value
                node.kind = .rule(QueryRule(
                    field: current.field,
                    op: current.op,
                    value: .init(range: range),
                    customField: current.customField
                ))
            }
        )
    }

    private var booleanBinding: Binding<Bool> {
        Binding(
            get: { current.value.bool ?? (current.value.number == 1) },
            set: {
                node.kind = .rule(QueryRule(
                    field: current.field,
                    op: current.op,
                    value: .init(bool: $0),
                    customField: current.customField
                ))
            }
        )
    }

    private var playlistMenu: some View {
        Menu {
            ForEach(app.library.playlists) { playlist in
                Button(playlist.displayName) {
                    node.kind = .rule(QueryRule(field: .playlistID, op: current.op, value: .init(text: playlist.id)))
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(selectedPlaylistName)
                    .foregroundStyle(current.value.text?.isEmpty == false ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .frame(width: 170, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.gray.opacity(0.3)))
        }
        .menuStyle(.borderlessButton)
    }

    private var selectedPlaylistName: String {
        guard let id = current.value.text, !id.isEmpty,
              let playlist = app.library.playlists.first(where: { $0.id == id }) else {
            return "Choose Playlist…".localized
        }
        return playlist.displayName
    }

    private var genrePicker: some View {
        Menu {
            ForEach(app.availableGenres) { genre in
                Button(genre.value ?? "") {
                    node.kind = .rule(QueryRule(field: .genre, op: current.op, value: .init(text: genre.value ?? "")))
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(current.value.text?.isEmpty == false ? current.value.text! : "Choose Genre…".localized)
                    .foregroundStyle(current.value.text?.isEmpty == false ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .frame(width: 170, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.gray.opacity(0.3)))
        }
        .menuStyle(.borderlessButton)
        .task { await app.loadGenresIfNeeded() }
    }

    private var textBinding: Binding<String> {
        Binding(
            get: { current.value.text ?? "" },
            set: {
                node.kind = .rule(QueryRule(
                    field: current.field,
                    op: current.op,
                    value: .init(text: $0),
                    customField: current.customField
                ))
            }
        )
    }

    private var daysTextBinding: Binding<String> {
        Binding(
            get: { current.value.number.map { String(max(0, Int($0))) } ?? "" },
            set: { newValue in
                let digits = newValue.filter(\.isNumber)
                let days = Int(digits) ?? 0
                node.kind = .rule(QueryRule(
                    field: current.field,
                    op: current.op,
                    value: .init(number: Double(days)),
                    customField: current.customField
                ))
            }
        )
    }

    private var numericTextBinding: Binding<String> {
        Binding(
            get: { numericDraft ?? current.value.displayText },
            set: { newValue in
                let sanitized = Self.sanitizedSignedDecimal(newValue)
                numericDraft = sanitized
                guard let num = Double(sanitized) else { return }
                node.kind = .rule(QueryRule(
                    field: current.field,
                    op: current.op,
                    value: .init(number: num),
                    customField: current.customField
                ))
            }
        )
    }
}

private extension RuleRow {
    static func defaultValue(for field: QueryField, op: QueryOperator) -> QueryValue {
        if op.expectsBoolean || field.isBoolean { return .init(bool: true) }
        if op.expectsDays { return .init(number: 30) }
        if op == .inTheRange { return .init(range: [.number(0), .number(0)]) }
        if field.isNumeric { return .init(number: 0) }
        return .emptyText
    }

    static func normalizedValue(_ existing: QueryValue, for field: QueryField, op: QueryOperator) -> QueryValue {
        if op.expectsBoolean || field.isBoolean {
            return .init(bool: existing.bool ?? (existing.number != 0))
        }
        if op.expectsDays {
            return .init(number: Double(Int(existing.number ?? 30)))
        }
        if op == .inTheRange {
            return existing.range != nil ? existing : .init(range: [.number(0), .number(0)])
        }
        if field.isNumeric {
            return .init(number: existing.number ?? 0)
        }
        return .init(text: existing.text ?? "")
    }

    static func sanitizedSignedDecimal(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        var result = ""
        var sawDot = false
        for (idx, char) in trimmed.enumerated() {
            if char == "-" && idx == 0 {
                result.append(char)
            } else if char == "." && !sawDot {
                sawDot = true
                result.append(char)
            } else if char.isNumber {
                result.append(char)
            }
        }
        return result
    }
}
