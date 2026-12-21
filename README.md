# 墨枝

墨枝是一款本地思维导图编辑器，提供 macOS 版和 Windows x64 预览版。可以打开、编辑和保存 `.xmind`，也可以通过 MCP 让 AI 在后台操作导图。

[下载 macOS 安装包和 Windows 便携包](https://github.com/qingmotongxue/mozhi/releases/latest)

**Windows 版未经 Windows 实机测试。** Windows 支持编辑富文本笔记、给连续主题添加外框、拖动关联线控制点，以及插入和等比缩放主题图片。这些内容随 `.xmind` 文件保存，可在 Mac 和 Windows 之间继续编辑。[Windows 版操作说明](Windows/README.md)

## macOS 实机截图

### 主题笔记、标签和链接

![墨枝在 macOS 上编辑新品评审导图的主题笔记、标签和链接](docs/screenshots/macos-topic-details.png)

### 100% 居中与子画布标签

![墨枝以 100% 缩放打开新品上市计划，中心主题位于画布中央，窗口底部并排列出六张子画布](docs/screenshots/macos-sheet-tabs.png)

### 最近打开侧栏

![墨枝左侧栏列出两份最近打开的导图，右侧画布显示选中的新品上市计划](docs/screenshots/macos-recent-sidebar.png)

### 导图画布

项目示例包含双向分支、外框、概要和关联线。

![墨枝在 macOS 上显示新品上市计划的双向导图](docs/screenshots/macos-mindmap.png)

### 时间轴与夜间模式

同一编辑器可把分支排成横向时间轴，适合查看里程碑和上新节奏。

![墨枝在 macOS 夜间模式下显示上新排期时间轴](docs/screenshots/macos-timeline-dark.png)

## macOS 功能

- 左侧栏可切换「大纲」和「最近打开」。启动时即可按缩略图、文件名或文件夹找回导图，点选后在当前窗口继续编辑。按 ⇧⌘O 可随时打开最近列表。
- 打开导图或切换子画布时，中心主题以 100% 居中显示。按 ⌘0 可查看整张导图。
- 子画布在窗口底部按文件顺序并排显示。单击标签切换，双击改名，标签多时可横向滚动。
- 打开和保存现代 `.xmind` 与 XMind 8 文件。在「另存为」中选择「Markdown 大纲 (.md)」，可把所有画布、折叠分支、标签、网页链接和笔记正文导出到一个文件。导出后可继续编辑原导图。macOS 还支持导出 XMind 副本、PNG 和 PDF。
- 提供双向导图、左右逻辑图、向下组织图、时间轴和大纲视图。
- 鼠标移到主题上即可选中。双击空白画布可新建自由主题。把自由主题拖近分支末端，可以连同子主题一起挂到该分支下。拖到两个分支之间，按画布上的插入标记松手，即可成为同级主题。支持框选、折叠分支、概要、外框和可调节的关联线。
- 在「插入」里给主题写笔记、添加标签。笔记支持粗体、斜体、下划线、列表和超链接。点击主题旁的笔记图标或下方的标签即可继续编辑。
- 主题可以链接到网页、本地文件、文件夹或其他画布的主题。点击链接图标即可打开目标。本地文件链接指向原件，需要随导图携带的文件可用「插入文件」作为附件。
- 图片显示在主题文字上方，可单独选中并拖动角点等比缩放。图片和附件随 `.xmind` 保存。
- 在 Mac 上双击窗口左上角的文件名可原位改名。原目录可写时，文件在原处改名。对于来自只读目录的导图，墨枝将当前内容以新名称存入本地导图库，并在「最近打开」中显示新文件。已命名文档支持自动保存。

## 安装

- **macOS（Apple 芯片，macOS 13 及以上）**　打开 DMG，将「墨枝」拖到「应用程序」。发布包采用本地临时签名，尚未经过 Apple 公证。
- **Windows（x64）**　将 ZIP 完整解压，双击 `Mozhi.exe`。便携包内含 .NET 桌面运行时。

将墨枝设为 `.xmind` 文件的默认打开方式后，文件使用带墨绿色折枝标记的文档图标。Windows 用户请先启动一次墨枝，并将 `MozhiDocument.ico` 和 `Mozhi.exe` 保存在同一文件夹。

Windows 版在编辑期间保留导图内的图片和附件。若原文件被移走或改名，按 Ctrl+S 可在原路径重新保存。若同名文件已被修改或原目录无法写入，请在弹出的「另存为」窗口中选择新位置。

## 连接 AI

Windows 版点击「AI 连接」即可复制当前可执行文件的 MCP 配置，支持在后台创建、读取、编辑和保存文件。macOS 的连接方式如下。

点击工具栏右上方带代码括号的接口图标，打开「AI 连接」。可以复制 MCP 客户端配置或 Codex 添加命令，也可以暂停本地 AI 控制。

按默认路径安装后，可在终端为 Codex 添加服务。

```bash
codex mcp add mozhi -- '/Applications/墨枝.app/Contents/MacOS/Mozhi' --mcp
```

服务通过本机 stdio 与客户端通信。AI 默认在后台新建、打开、编辑和保存导图。后续调用可以用新建或打开时返回的 `documentId` 指定文档。用户明确想看墨枝窗口时，在打开、新建或定位工具中传入 `show: true`。

`mozhi_preview_map` 直接返回原生画布的 PNG，支持浅色和夜间配色，也可查看未保存的编辑。`mozhi_read_map` 用于读取主题结构，`mozhi_edit_map` 可批量编辑并一次撤销。后台导图保存后，可以用 `mozhi_close_document` 释放。

## 从源码构建

### macOS

需要 macOS 和 Xcode Command Line Tools。构建 Apple 芯片版本时，在仓库根目录执行以下命令。

```bash
bash build.sh
open 'build/墨枝.app'
```

如需打包 DMG，可在 Python 虚拟环境中安装 `dmgbuild` 后运行打包脚本。

```bash
python3 -m venv .venv
source .venv/bin/activate
python -m pip install 'dmgbuild==1.6.7'
bash package-dmg.sh "$PWD/build/墨枝.app" "$PWD/build/Mozhi-macOS-arm64.dmg"
```

### Windows x64

使用 .NET 10 SDK 和 Python 3，在仓库根目录执行以下命令。脚本会在 `build` 中生成包含可执行文件、使用说明和许可证的 ZIP。

```bash
python3 Windows/package.py
```

## 许可证

[MIT](LICENSE)
