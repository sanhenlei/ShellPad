# ShellPad

单窗口 macOS 终端工作台：**左侧快捷命令与笔记面板 + 右侧终端**。终端引擎基于 [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)（MIT）跑真实登录 shell，无需维护自研终端模拟器，精力只放在命令与笔记上。

## 功能

- **终端多标签（右侧）**
  - ⌘T 或 "+" 可提前新建多个终端页签，每个页签独立登录 shell（`$SHELL -l`，dotfiles 完整生效）
  - 切换页签时 shell 持续运行，输出不丢失；关闭页签终止对应 shell；重开 shell 只影响当前页签
  - 字体/字号/配色主题（浅色、One Dark、Solarized Dark、高对比深色）全局设置，热更新
- **资料库面板（左侧，固定宽度可拖拽调整，打开/关闭文件面板不影响）**
  - 命令与笔记**分页签切换**浏览，互不混排
  - 快捷命令（`commands/<分组>/<标题>.sh`）与 Markdown 笔记（`notes/<分组>/<标题>.md`）
  - 磁盘格式与 ApexTerm 资料库工作台完全互通，可直接共用 `~/Documents/AetherTerm`，两 App 同时使用互不干扰（原子写）
  - 命令交互：填入按钮**单击 = 仅输入不执行，⌥ 点按 = 立即执行**（发送到当前激活的终端页签）；发送前 Ctrl+U 清掉半输入行
  - `{{var}}` 占位符弹窗询问（`{{date}}` 自动替换为当天日期）；笔记支持 编辑/分屏/预览 三态
  - Finder 或其他 App 改动文件后自动刷新（300ms 防抖）；删除进废纸篓
- **进程与服务监视中心**（工具栏 ⌘I 进入）
  - 活跃进程 Top 45（排序/搜索/SIGTERM·SIGKILL·SIGHUP，核心进程保护）
  - 监听端口（lsof，公网暴露标记）· launchd 服务（brew 服务一眼可见）
- **文件面板**（默认关闭，工具栏文件夹图标开启；隐藏时不占资源；可停靠上/下/左/右）
  - 本地目录浏览、新建/重命名/删除（废纸篓）、拖入复制（同名自动"副本"）、拖出直接给文件、路径书签、双击快速编辑文本文件、一键在当前终端页签 cd 到面板路径
  - 终端回滚行数在设置中可调（默认 2000 行，重开 Shell 后生效）

## 构建与运行

```bash
swift build                 # 开发构建
swift test                  # 59 个单元测试
./scripts/build_local.sh    # Release 打包并安装到 /Applications（默认；保留一次回滚备份）
                            # 应用运行中会询问「覆盖并重启」，非交互环境自动跳过安装
./scripts/build_local.sh --no-install   # 只打包不安装
```

仅装 Command Line Tools 的机器脚本会自动回退 26.5 SDK 绕过 SwiftUI 宏插件问题（与 ApexTerm 同方案）。

## 目录结构

```
Sources/ShellPadCore/   # 纯逻辑层：LibraryStore 兼容层、命令插值、监控解析器、本地文件后端
Sources/ShellPad/       # App：主窗口、侧栏、终端容器、监视中心、文件面板、设置
Tests/ShellPadCoreTests/
scripts/build_local.sh
```

## 与 ApexTerm 的关系

从 ApexTerm 只读移植（零改动复制后裁剪）了：资料库工作台磁盘格式与清洗规则、`{{var}}` 插值、进程/端口解析器与 macOS 指标探针、指标胶囊视图、SFTP 面板的表格/路径栏/四向停靠交互模式（后端换 FileManager）。不包含任何 SSH/SFTP 协议代码——需要连远端时在终端里 `ssh` 即可。
