import ShellPadCore
import SwiftUI

/// `{{var}}` 变量询问弹窗：为未解析占位符收集输入并插值
struct VariableInputSheet: View {
    let prompt: LibrarySidebarView.VariablePrompt
    let onDone: (String) -> Void
    let onCancel: () -> Void

    @State private var values: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(prompt.executeNow ? "填写变量后立即执行" : "填写变量后填入终端")
                .font(.headline)

            ForEach(prompt.variables, id: \.self) { name in
                HStack(spacing: 10) {
                    Text("{{\(name)}}")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 130, alignment: .leading)
                    TextField("必填", text: binding(for: name))
                        .textFieldStyle(.roundedBorder)
                }
            }

            HStack {
                Text("{{date}} 将自动替换为今天日期")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("取消", role: .cancel) { onCancel() }
                Button(prompt.executeNow ? "执行" : "填入", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isComplete)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear {
            for name in prompt.variables where values[name] == nil {
                values[name] = ""
            }
        }
    }

    private var isComplete: Bool {
        prompt.variables.allSatisfy { name in
            !(values[name] ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    private func binding(for name: String) -> Binding<String> {
        Binding(
            get: { values[name] ?? "" },
            set: { values[name] = $0 }
        )
    }

    private func submit() {
        let context = values.mapValues { $0.trimmingCharacters(in: .whitespaces) }
        onDone(CommandTemplate.resolved(command: prompt.command, context: context))
    }
}
