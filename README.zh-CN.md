<p align="center">
  <img src="docs/banner.png" alt="Peg — 免费的 macOS 截图工具" width="100%">
</p>

<h1 align="center">Peg</h1>

<p align="center">
  免费开源的 macOS 截图工具。
</p>

<p align="center">
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-blue">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-AppKit-orange">
  <img alt="无第三方依赖" src="https://img.shields.io/badge/dependencies-none-brightgreen">
  <img alt="MIT" src="https://img.shields.io/badge/license-MIT-green">
</p>

<p align="center">
  <a href="README.md">English</a>
</p>

Peg 常驻菜单栏，做的都是日常截图的事：框一块区域或一个窗口、随手标注、
把图贴在屏幕上、把长页面接成一张、录一小段 GIF。最近的截图会挂到菜单栏下面
的一条绳子上 —— 晾衣绳这个想法来自 [Tendedero](https://github.com/mrthomaswebb/tendedero)。

纯 AppKit 实现，免费使用与修改。没有账号，没有统计，后台不联网。
只申请「屏幕录制」一个权限。

## 功能

| | |
|---|---|
| **冻结整屏再框选** | 先把每个屏幕拍成静止画面再出选区，遮罩不会进图，放大镜拿到的是真实像素。 |
| **窗口吸附** | 指针停在哪个窗口上就描出哪个，单击取整窗，按住拖动则自己框。 |
| **选区内直接标注** | 矩形、椭圆、箭头、画笔、荧光笔、文字、序号、马赛克、模糊，九种工具直接画在 GPU 冻结画面上；支持完整撤销/重做（`⌘Z` / `⇧⌘Z`）、按住 `⇧` 画正图形、8 方向调框与方向键微调；画好的标注可再拖动、改色、改大小。 |
| **离线 OCR 识字** | 基于系统原生 Vision 框架，离线极速识别中英文文字，截图工具条（`E`）、贴图右键、晾图绳右键、历史窗口均可一键提取并复制。 |
| **滚动长截图** | 手动滚动，后台线程按行指纹对齐拼接，上下都能接；框旁边实时显示拼接预览与分辨率。 |
| **GIF / MP4 录屏** | 基于 `SCStream` 持续流录制，支持 GIF（真实帧间隔 + 静止帧合并瘦身）和 30fps 硬件编码 MP4，随时可停止或取消。 |
| **晾图绳** | 最近的截图挂在 GPU 加速起伏的绳子上，每张纸下方标着拍摄时间；悬浮 Retina 预览（支持动图播放）、单击复制、⌘ 多选一起拖出（按住 ⌥ 拖则松手处贴图）、右键标注/识字、双击打开。想法来自 Tendedero。 |
| **贴图** | 任意截图可浮在其他窗口之上，支持拖动、滚轮缩放、`⌘+滚轮` 调透明度、右键鼠标穿透/识字/标注、双击或 `Esc` 关闭；剪贴板文字可贴成带行号和语法高亮的深色代码卡片，自动跳过密码管理器隐私内容。 |
| **历史** | `⌃⌥H` 异步秒开磁盘上的全部截图与录屏，支持搜索、单击选中、双击标注、拖出、识字、贴图、删除。 |
| **设置** | 保存位置、PNG/JPEG 质量、GIF/MP4 录屏格式、登录时自动启动、自动复制、历史保留、圆角、Dock 图标、晾图绳大小与时机，以及带冲突提示的自定义快捷键（支持 `F1`–`F12`）。 |

## 界面

以下截图里的一切都是假的——假桌面、假文档、假文件名，只为了展示 Peg 本身。

**框选或整窗。** 数字键选工具，`⏎` 完成，`P` 贴图，`L` 长截图；放大镜读的是真实像素。

<p align="center">
  <img src="docs/screen-snip.png" alt="选区、工具条与放大镜" width="100%">
</p>

**晾图绳。** 最近的截图挂在菜单栏下面，每张纸下方标着拍摄时间；悬浮预览，单击复制，⌘ 点选几张后一起拖出，或拖到任何地方。

<p align="center">
  <img src="docs/screen-shelf.png" alt="挂满截图的晾图绳" width="100%">
</p>

**什么都能贴。** 复制的文字会变成带行号和语法着色的代码卡片，复制的图片会变成浮在其他窗口之上的贴图。

<p align="center">
  <img src="docs/screen-code.png" alt="贴在屏幕上的代码卡片" width="100%">
</p>

## 快捷键

| 按键 | 作用 |
|---|---|
| `⌥Q` | 截图并保存 —— 松开鼠标就已经复制并存盘 |
| `⌥1` | 截图并批注 —— 框完出现工具条 |
| `⌃⌥G` | 录屏（GIF / MP4）—— 框住区域，再按一次结束 |
| `⌃⌥L` | 长截图 —— 框住区域后手动滚动，帧会自动拼接 |
| `⌥3` | 贴到屏幕：第一次贴最近一次复制的内容，再按依次往回翻（图片贴成图、文字贴成语法高亮代码卡片，自动跳过密码管理器内容） |
| `⌃⌥H` | 截图历史 |
| `<` `>` | 截图时回看之前的画面：冻结帧、选区、标注都会恢复，可以直接改（即 `,` `.` 两个键，带不带 ⇧ 都行） |
| `⌃⌥S` | 收起 / 放下晾图绳 |

已有选框：在框内拖动＝整体移动，拖动四边或四角＝缩放，方向键微调 1px（`⇧` 为 10px），`⌘A` 全屏，在框外拖动重新拉框。

框选时：`R` `O` `A` `D` `H` `T` `N` `M` `B`（或 `1`–`9`）选工具（矩形、椭圆、箭头、画笔、荧光笔、文字、序号、马赛克、模糊），
按住 `⇧` 约束正图形 / 45° 箭头，`⌘Z` / `⇧⌘Z` 撤销重做，`E` 离线识字，`P` 贴图，`L` 长截图，`⏎` 或 `⌘C` 完成，`c` / `⇧c` 复制色值，
`Esc` 先退出工具、再按取消整张截图。工具激活时滚轮可调大小（`[`、`]` 同效），
已放下的文字可以拖动、双击改字；在文字框里按 `⏎` 直接完成整张截图，`⇧⏎` 或 `⌥⏎` 换行。

截图时按住 `⇧` 会把 Peg 自己的窗口也拍进去（晾图绳、贴图、设置窗口），
用来描述 Peg 自身的问题；也可以在菜单里勾选「截图包含 Peg 自己的窗口」长期开启。

## 安装

### 直接下载

从 [Releases](https://github.com/ursasi/peg/releases) 下载 `Peg-0.8.0.zip`，解压后双击
`install.command`：它会把 Peg 放进 `/Applications`、去掉隔离属性，然后打开。

装好之后，菜单里的「检查更新…」会去 GitHub 看有没有新版本，可以直接下载并替换，
不用再回到这里手动装。

macOS 会拒绝运行未公证的 app 并提示"已损坏"——文件没坏，只是 Gatekeeper 不肯放行。
如果你想手动做，把 `Peg.app` 拖进 `/Applications` 后执行：

```bash
xattr -dr com.apple.quarantine /Applications/Peg.app
```

### 自己编译

Peg 没有做公证，也可以自己编译：

```bash
git clone https://github.com/ursasi/peg.git
cd peg
bash scripts/build-app.sh
cp -R build/Peg.app /Applications/
open -a /Applications/Peg.app
```

第一次截图会请求**屏幕录制**权限。勾选之后要重启一次 Peg —— 系统只在 App
重启后才把画面交给它。构建脚本会用找到的第一个签名身份签名，所以重新编译不会
让权限失效。

需要 macOS 14 或更新版本，以及 Swift 工具链（Xcode 或 Command Line Tools）。

## 目录结构

```
Sources/Peg
├── App         入口、菜单栏项、快捷键、权限、调试日志
├── Capture     屏幕捕获、截图会话、选区图层、窗口查找
├── Annotate    标注模型、渲染、画布、编辑器
├── Scroll      取帧、匹配、拼接与自检
├── Record      GIF 录制与 HUD/选区框
├── Shelf       晾图绳面板、卡片、悬浮预览
├── Pin         置顶贴图窗口
├── History     历史窗口与保留策略
├── Settings    设置窗口与默认值
└── Support     显示器、剪贴板/存储、圆角
Tools
├── Design      App 标记，两个生成器共用
├── MakeIcon    构建时生成 AppIcon.icns
└── MakeBanner  生成 docs/banner.png
```

## 开发

```bash
swift build                 # 编译
bash scripts/build-app.sh   # 编译 + 生成图标 + 签名 Peg.app
PEG_SELFTEST=1 .build/debug/Peg   # 长截图匹配/拼接自检
PEG_DEMO=shelf|snip|overlay|settings|annotate  # 不截图直接打开某个界面
```

`PEG_DEBUG=1` 会打开测试通道：往 `/tmp/peg-cmd` 写一条命令（`snip`、`record`、
`hover:N`、`click:x,y` …），日志写到 `/tmp/peg-debug.log`。这样自动化不必伪造
全系统键盘事件。

## 已知限制

- 一次只能选一个屏幕，不支持跨屏选区。
- 长截图必须手动滚动；对不齐的帧会直接拒绝，不猜。
- 复制 GIF 走的是剪贴板图片，粘出来是静态帧；要动图请拖文件。
- 只支持 macOS 14 以上，且没有公证。

## 许可

MIT，见 [LICENSE](LICENSE)。
