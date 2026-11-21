# ShellPad 工程规范（简版）

单窗口 macOS 终端工作台：左侧命令/笔记面板 + 右侧 SwiftTerm 终端。个人自用项目，无发布流水线。

## 构建与测试

- 开发构建：`swift build`；全量测试：`swift test`（改动 `ShellPadCore` 后必须全绿）
- 本地打包：`./scripts/build_local.sh [--install|--test]`，产物 ad-hoc 签名**仅限本机自用，严禁对外分发**
- 工具链探测顺序：`DEVELOPER_DIR` → `/Applications/Xcode.app` → `~/Downloads/Xcode.app` → CLT + `SDKROOT=MacOSX26.5.sdk`（绕过 SwiftUIMacros），同一台机器固定一种工具链，勿清 `.build` 缓存

## 架构

- `ShellPadCore`：纯逻辑，无 UI 依赖，全部单测覆盖于此
  - `Library/`：LibraryStore（磁盘格式与 ApexTerm 资料库工作台双向兼容：`commands/**/*.sh`、`notes/**/*.md`，一层子目录=分组，路径即元数据）、CommandTemplate（`{{var}}`/`{{date}}` 插值）
  - `Monitor/`：ProcessDetailItem/AgentlessMonitor/ServerMetrics（移植自 ApexTerm，Darwin 探针）、LaunchdServiceParser（新写）、LocalCommandRunner（`/bin/sh -c` 执行通道）
  - `Files/`：FileEntry、LocalFileBackend（FileManager 后端，Finder 语义：拖入=复制、删除=废纸篓）
- `ShellPad`（App target）：SwiftUI 为主，SwiftTerm 为 NSView 桥接；`PadStyle` 为设计令牌（ApexTerm ApexStyle 的轻量等价物，16pt 基准网格）
- 设置统一走 `ShellPadSettings`（UserDefaults，key 前缀 `shellpad.`）

## 红线与约定

- 资料库写回必须保持与 ApexTerm 互通：文件名清洗（`/` `:` `\`→`-`、去前导 `.`）、去重后缀 `" 2"`、`Data.write(.atomic)`、删除优先 `trashItem`
- 命令注入语义保持：Ctrl+U（`\u{15}`）前缀 + 命令 +（执行时换行）
- v1 明确不做：SSH/SFTP 协议栈、会话管理、隧道、钥匙串、iCloud 同步、更新器；连远端在终端里 `ssh`
- 从 ApexTerm 移植代码时只读复制到本仓库改造，禁止改动 ApexTerm 仓库
- 提交信息遵循 Conventional Commits（`feat:` / `fix:` / `test:` / `docs:` / `chore:`）
