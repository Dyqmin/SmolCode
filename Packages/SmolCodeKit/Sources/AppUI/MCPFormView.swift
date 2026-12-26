import AppCore
import Layouts
import Runners
import SwiftUI

/// The fields of a form an MCP server asks for, or the page it wants opened (ADR 0224). The card around it has the buttons.
struct MCPFormView: View {
    let form: MCPForm
    /// The values so far, by field; a field without one is left out of the answer.
    @Binding var values: [String: JSONValue]
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.m) {
            Text(form.message).font(.ui(.callout)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if let url = form.url {
                // The whole address: where it leads is what the user decides on.
                Text(url.absoluteString).font(.uiMono(.callout)).foregroundStyle(.textSecondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            // A long form scrolls: the card's buttons stay in the window.
            if form.fields.count > 6 {
                ScrollView { fields.frame(maxWidth: .infinity, alignment: .leading) }.frame(height: 340)
            } else {
                fields
            }
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: theme.spacing.m) {
            ForEach(form.fields) { field in
                VStack(alignment: .leading, spacing: theme.spacing.xs) {
                    if field.kind != .toggle {
                        Text(field.isRequired ? field.title : "\(field.title) (optional)").font(.ui(.callout).weight(.medium))
                    }
                    control(field)
                    if let detail = field.detail { hint(detail) }
                    if let value = values[field.id], !field.accepts(value) { hint(Self.limits(field)) }
                }
            }
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.ui(.caption)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func control(_ field: MCPForm.Field) -> some View {
        switch field.kind {
        case .text:
            TextField(field.title, text: text(field.id) { .string($0) }, prompt: Text(""))
                .labelsHidden().textFieldStyle(.roundedBorder)
        case .number:
            // What isn't a number is kept as typed, so the field doesn't fight the user; it isn't accepted.
            TextField(field.title, text: text(field.id) { Double($0).map(JSONValue.number) ?? .string($0) }, prompt: Text(""))
                .labelsHidden().textFieldStyle(.roundedBorder).frame(maxWidth: 160)
        case .toggle:
            Toggle(field.title, isOn: Binding(get: { values[field.id]?.boolValue ?? false }, set: { values[field.id] = .bool($0) }))
                .font(.ui(.callout))
        case .choice(let choices):
            Picker(field.title, selection: Binding(get: { values[field.id]?.stringValue }, set: { values[field.id] = $0.map(JSONValue.string) })) {
                if !field.isRequired || values[field.id] == nil { Text("Not set").tag(String?.none) }
                ForEach(choices, id: \.value) { Text($0.title).tag(String?.some($0.value)) }
            }
            .labelsHidden().fixedSize()
        case .choices(let choices, _, _):
            VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                ForEach(choices, id: \.value) { c in
                    Toggle(c.title, isOn: Binding(
                        get: { values[field.id]?.arrayValue?.contains(.string(c.value)) == true },
                        set: { on in
                            var chosen = values[field.id]?.arrayValue ?? []
                            chosen.removeAll { $0 == .string(c.value) }
                            if on { chosen.append(.string(c.value)) }
                            values[field.id] = chosen.isEmpty ? nil : .array(chosen)
                        }))
                        .toggleStyle(.checkbox).font(.ui(.callout))
                }
            }
        }
    }

    private func text(_ id: String, _ value: @escaping (String) -> JSONValue) -> Binding<String> {
        Binding(get: { Self.shown(values[id]) }, set: { values[id] = $0.isEmpty ? nil : value($0) })
    }

    private static func shown(_ value: JSONValue?) -> String {
        guard let n = value?.doubleValue else { return value?.stringValue ?? "" }
        return Int(exactly: n).map(String.init) ?? String(n)
    }

    /// What the server accepts, for a value that isn't.
    static func limits(_ field: MCPForm.Field) -> String {
        func range(_ low: String?, _ high: String?, _ unit: String) -> String {
            switch (low, high) {
            case (let low?, let high?): " from \(low) to \(high)\(unit)"
            case (let low?, nil): " of at least \(low)\(unit)"
            case (nil, let high?): " of at most \(high)\(unit)"
            case (nil, nil): ""
            }
        }
        return switch field.kind {
        case .text(let low, let high): "Enter a text" + range(low.map(String.init), high.map(String.init), " characters")
        case .number(let integer, let low, let high):
            "Enter a \(integer ? "whole " : "")number" + range(low.map { shown(.number($0)) }, high.map { shown(.number($0)) }, "")
        case .choices(_, let low, let high): "Choose a number" + range(low.map(String.init), high.map(String.init), "")
        case .choice, .toggle: "Choose one"
        }
    }
}
