import ShellPadCore
import SwiftUI

@main
struct ShellPadApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            MainWindowView()
                .frame(minWidth: 900, minHeight: 560)
        }
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            CommandGroup(replacing: .newItem) {} // 单窗口工具，去掉“新建文件”菜单
            CommandGroup(after: .sidebar) {
                Button("显示/隐藏文件面板 (⌘\\)") {
                    ShellPadSettings.shared.filePanelVisible.toggle()
                }
                .keyboardShortcut("\\", modifiers: .command)
            }
        }

        Settings {
            SettingsView()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {}
