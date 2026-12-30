import SwiftUI
import AIQuotaCore

@MainActor
final class RemoteHostFormViewModel: ObservableObject {
    enum Mode {
        case add
        case edit(RemoteHostConfig)
    }

    let mode: Mode
    @Published var name: String
    @Published var sshTarget: String
    @Published var portText: String
    @Published var isEnabled: Bool
    @Published var isTesting: Bool = false
    @Published var testResultMessage: String?
    @Published var testResultOK: Bool?

    init(mode: Mode) {
        self.mode = mode
        switch mode {
        case .add:
            self.name = ""
            self.sshTarget = ""
            self.portText = "22"
            self.isEnabled = true
        case .edit(let existing):
            self.name = existing.name
            self.sshTarget = existing.sshTarget
            self.portText = String(existing.port)
            self.isEnabled = existing.isEnabled
        }
    }

    var isEditing: Bool {
        if case .edit = mode { return true }
        return false
    }

    var trimmedTarget: String {
        sshTarget.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var parsedPort: Int {
        let p = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 22
        return (1...65535).contains(p) ? p : 22
    }

    var canSave: Bool {
        !trimmedTarget.isEmpty
    }

    func buildConfig() -> RemoteHostConfig {
        let effectiveName = trimmedName.isEmpty ? trimmedTarget : trimmedName
        switch mode {
        case .add:
            return RemoteHostConfig(
                name: effectiveName,
                sshTarget: trimmedTarget,
                port: parsedPort,
                isEnabled: isEnabled
            )
        case .edit(var existing):
            existing.name = effectiveName
            existing.sshTarget = trimmedTarget
            existing.port = parsedPort
            existing.isEnabled = isEnabled
            return existing
        }
    }
}

struct AddEditRemoteHostSheet: View {
    @ObservedObject var controller: AppController
    @ObservedObject var vm: RemoteHostFormViewModel
    @Environment(\.dismiss) private var dismiss

    init(mode: RemoteHostFormViewModel.Mode, controller: AppController) {
        self.controller = controller
        self.vm = RemoteHostFormViewModel(mode: mode)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(vm.isEditing ? "编辑远端主机" : "添加远端主机")
                    .font(.title3.bold())
                Text("通过 SSH 免密只读执行内置 Python 脚本，仅回传精简 Token 统计（不含对话正文）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Form {
                TextField("设备名称", text: $vm.name, prompt: Text("例如：小主机"))
                TextField("SSH 地址", text: $vm.sshTarget, prompt: Text("user@192.168.1.10 或 ~/.ssh/config 别名"))
                TextField("SSH 端口", text: $vm.portText, prompt: Text("22"))
                Toggle("启用自动同步", isOn: $vm.isEnabled)
            }
            .formStyle(.grouped)

            if let msg = vm.testResultMessage {
                HStack(spacing: 6) {
                    Image(systemName: (vm.testResultOK ?? false) ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle((vm.testResultOK ?? false) ? .green : .orange)
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(((vm.testResultOK ?? false) ? Color.green : Color.orange).opacity(0.08))
                )
            }

            HStack {
                Button {
                    let config = vm.buildConfig()
                    vm.isTesting = true
                    vm.testResultMessage = nil
                    vm.testResultOK = nil
                    Task {
                        let res = await controller.testRemoteHost(config)
                        vm.testResultOK = res.ok
                        vm.testResultMessage = res.message
                        vm.isTesting = false
                    }
                } label: {
                    if vm.isTesting {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.small)
                            Text("测试中…")
                        }
                    } else {
                        Label("测试连接", systemImage: "antenna.radiowaves.left.and.right")
                    }
                }
                .disabled(!vm.canSave || vm.isTesting)

                Spacer()

                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("保存") {
                    let config = vm.buildConfig()
                    if vm.isEditing {
                        controller.updateRemoteHost(config)
                    } else {
                        controller.addRemoteHost(config)
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!vm.canSave)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
