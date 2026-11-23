# 避雷点 / 踩坑记录

# SwiftUI sheet 大内容卡死与 ViewThatFits 排版陷阱（2026-11 笔记编辑弹窗）

## 1. 坑 1：sheet 呈现动画 × 自适应内容 = 逐帧全量重排（表现：2FPS "卡死、窗口不弹出"）
- macOS SwiftUI sheet 呈现动画逐帧变化宽度 proposal。内容宽度自适应（minWidth→∞）时，TextEditor/MarkdownUI 全文每帧重新排版；400 行笔记实测 debug/release 均 ~80-140ms/帧，大笔记 300-500ms/帧，动画期间主线程打满，用户观感即"窗口不弹出、程序卡死"。
- **解法：sheet 内容用固定尺寸 `frame(width:height:)`（吸收 proposal 变化→动画期间零重排，实测 0ms/帧），外层再套 `frame(minWidth:minHeight:)` + SheetResizer 让窗口可拖大（内容居中，不跟随拉伸）。**
- 排版成本不受编译优化影响（Debug ≈ Release），别指望 release 模式救人。

## 坑 2：ViewThatFits 包长文本双分支 = 布局成本 ~40 倍
- ViewThatFits{ 自然高度分支, ScrollView(maxHeight) 分支 } 对长文本两分支各排版一份，实测纯 Text 400 行：双分支 85-145ms/帧 vs 单分支 2-10ms/帧。
- **解法：先离线测量高度（NSAttributedString.boundingRect 保守宽度+行距补偿，NSCache 缓存）再条件渲染单分支**；短→自然高度，长→ScrollView 固定 height（注意 ScrollView 用 maxHeight 在具体 proposal 下是贪心的，会占满上限，必须用精确 height）。

## 附带
- MarkdownUI 2.4 无内置语法高亮，只有 CodeSyntaxHighlighter 协议（默认纯文本）；自写正则分词器 + AttributedString 着色即可，着色结果按内容缓存（动画每帧重调 highlightCode）。
- ICU 正则 alternation 分支必须显式包捕获组，否则 match.range(at: 1) 越界崩溃。
- 相关文件：NoteEditorSheet.swift / CommandEditorSheet.swift / NoteCodeHighlighter.swift / SheetResizer.swift
