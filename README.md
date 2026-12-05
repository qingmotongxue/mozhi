# 墨枝

墨枝是用 Swift 和 AppKit 编写的轻量 macOS 思维导图编辑器。可以在本机打开、编辑和保存 `.xmind`，也可以通过原生 MCP 让 AI 直接操作导图。

[下载 macOS 安装包](https://github.com/qingmotongxue/mozhi/releases/latest)

## 实机截图

### 导图画布

项目示例包含双向分支、外框、概要和关联线。

![墨枝在 macOS 上显示新品上市计划的双向导图](docs/screenshots/macos-mindmap.png)

### 时间轴与夜间模式

同一编辑器可把分支排成横向时间轴，适合查看里程碑和上新节奏。

![墨枝在 macOS 夜间模式下显示上新排期时间轴](docs/screenshots/macos-timeline-dark.png)

## 功能

- 打开和保存现代 `.xmind` 与 XMind 8 文件，可导出 XMind 副本、PNG、PDF 和 Markdown。
- 提供双向导图、左右逻辑图、向下组织图、时间轴和大纲视图。
- 支持框选、拖动主题、折叠分支、概要、外框和可调节的关联线。
- 图片显示在主题文字上方，可单独选中并拖动角点等比缩放。图片和附件随 `.xmind` 保存。
- 支持文件名原位编辑、已命名文档的自动保存和夜间模式。

## 安装

适用于 Apple 芯片、macOS 13 及以上。下载 DMG 并打开，将「墨枝」拖到「应用程序」。

发布包采用本地临时签名，尚未经过 Apple 公证。下方也提供了从源码构建的方法。

## 连接 AI

点击工具栏右上方带代码括号的接口图标，打开「AI 连接」。可以复制 MCP 客户端配置或 Codex 添加命令，也可以暂停本地 AI 控制。

按默认路径安装后，可在终端为 Codex 添加服务。

```bash
codex mcp add mozhi -- '/Applications/墨枝.app/Contents/MacOS/Mozhi' --mcp
```

服务通过本机 stdio 与客户端通信。AI 可以列出打开的文档、新建或打开 `.xmind`、读取或搜索主题、批量编辑、定位主题和保存。修改即时反映在画布上，整批编辑可一次撤销。

## 从源码构建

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

## 许可证

[MIT](LICENSE)
