# SlimNaotu — Swift 原生版桌面脑图

同功能、同数据、同界面的轻量复刻：用 **Swift (AppKit + WKWebView)** 替换 Electron 运行时，
安装体积从约 **240 MB → 3.4 MB**，功能与文件格式完全保留。

## 体积对比

| 版本 | 运行时 | .app 体积 |
|---|---|---|
| 原版（Electron 33 + kityminder） | Chromium + Node.js | ≈ 240 MB |
| **SlimNaotu（本分支）** | 系统 WebKit + 原生 Swift | **≈ 3.4 MB** |

前端 bundle（kityminder 编辑器）只有 2.5 MB，原版体积的大头是 Electron 自带的
Chromium/Node 运行时；改用系统自带的 WebKit 后这部分完全消失。

## 为什么功能不会丢

原版渲染层（`app/src/**` 编译出的 `dist/**`）的功能逻辑本来就跑在网页里，
只是通过 Electron 的 `nodeIntegration` 直接调用 Node/Electron API：

```
dist/index.js ── require("fs") / require("@electron/remote") / ipcRenderer
              └─ kityminder 编辑器（菜单、文件读写、导入导出、自动保存、偏好设置、首页…）
```

本分支**没有重写这些逻辑**，而是在 WKWebView 里加了一层 Node 兼容层：

```
Swift 原生壳 (slim/Sources)
  ├─ AppController       窗口 / open-file 文件关联 / 退出确认握手 / 窗口尺寸记忆
  ├─ BridgeRouter        fs、对话框、剪贴板面板、菜单、shell、child_process.exec
  ├─ MenuBuilder         把渲染层发来的菜单模板建成原生 NSMenu（回调仍在 JS）
  ├─ LocalHTTPServer     127.0.0.1 环回服务：静态资源 + 同步 fs API
  └─ WKWebView
        ├─ node-shim.js  提供 require / fs.*Sync / electron / @electron/remote / process
        └─ 原版 dist/**  零修改运行（含 kityminder、hotbox、搜索、紧凑模式、平滑缩放）
```

因为业务代码一行未改，菜单项、快捷键、自动保存、最近文件、首页、km/xmind/mm
读写、png/svg/txt 导出等行为与原版完全一致。

## 功能对照

| 功能 | 状态 |
|---|---|
| 百度脑图编辑器（思路/外观/视图三标签、主题、模板、字体、优先级、进度、备注、图片、超链接） | ✅ 原版前端 |
| 新建 / 打开 / 保存 / 另存为 / 关闭 / 生成副本 | ✅ |
| 打开最近文件（含清除记录） | ✅ |
| km 文件读写（整文件 JSON，字段与旧版一致） | ✅ 同一套 `io`/`file` 代码 |
| xmind 导入（content.json / content.xml，JSZip 解包） | ✅ |
| FreeMind/MindManager `.mm` 导入 + 另存为 .mm | ✅ |
| 导出 png / svg / txt / km（原版跳过 md，保持一致） | ✅ canvas/SVG 在 WebKit 内完成 |
| 自动保存 + 默认保存目录 + 备份目录 | ✅ |
| 启动首页（目录内脑图卡片、新建/打开/在访达中打开） | ✅ |
| 偏好设置（日志写入磁盘、清理/打开日志目录） | ✅ |
| 四种语言 en / zh-CN / zh-TW / de（沿用原 locale JSON） | ✅ |
| 紧凑模式「其他样式」标签页、平滑缩放（Cmd+滚轮/触控板捏合） | ✅ 原版实现 |
| 搜索（Cmd+F）、hotbox 热盒、快捷键大全（Cmd+/） | ✅ 原版实现 |
| 双击 .km/.xmind/.mm 打开（文件关联 / 拖到 Dock） | ✅ Info.plist + open-file |
| 新建窗口（Cmd+Shift+N，每个窗口独立文档） | ✅ 单进程多窗口 |
| 窗口尺寸记忆（关闭时写回配置） | ✅ |
| 未保存退出提示（退出确认握手） | ✅ 与原版同流程 |
| 自动保存目录/备份目录可选择（NSOpenPanel） | ✅ |
| 检查更新 / 帮助链接（打开浏览器） | ✅ |

### 与原版的两处刻意差异

1. **新建窗口**：原版通过 `exec` 再启动一个 Electron 进程（代码里也标注了 TODO 想改）；
   原生版改为**同进程内新建窗口**，行为更稳，`exec` 调用仍然可用（映射为新窗口）。
2. **偏好设置里的“备份百度脑图到本地”** 指向原仓库文档链接，原样保留。

## 构建

依赖 Xcode Command Line Tools（提供 `swiftc`），不需要完整 Xcode。

```bash
# 一次性安装前端依赖
npm install
npx bower install --allow-root

# 构建（输出 ../OutApp/SlimNaotu.app）
./slim/build.sh

# 或指定输出目录
./slim/build.sh /path/to/out
```

打包流程：`node build.js`（编译 TS + 组装 dist）→ 复制 dist 到
`Contents/Resources/web/dist` → `swiftc -O` 编译壳 → 写入 Info.plist/图标 → ad-hoc 签名。

## 自检（无需人工点界面）

```bash
"OutApp/SlimNaotu.app/Contents/MacOS/SlimNaotu" --selftest
# 结果在统一日志：
/usr/bin/log show --predicate 'subsystem == "org.naotu.slimnaotu"' --last 2m --info --style compact
```

覆盖：importJson、saveKm、openKm、export text/svg/png、FreeMind 导出与 .mm 导入、
标题联动、PNG 二进制落盘。

## 数据兼容

用户数据目录沿用原版 Electron 的 `~/Library/Application Support/desktopnaotu`：
`naotu.config.json`（语言、自动保存、最近文件、窗口尺寸、紧凑模式）、`backup/`、`logs/`
都可以直接沿用，无需迁移。文件仍是原来的 `.km` JSON。

## 目录结构

```
slim/
├── build.sh                构建脚本
├── Info.plist              应用描述（含 km/xmind/mm 文档类型）
├── Sources/                Swift 壳
│   ├── main.swift          入口
│   ├── AppController.swift 生命周期、窗口、退出握手、open-file
│   ├── WindowController.swift WKWebView + 消息桥 + 启动注入
│   ├── BridgeRouter.swift  fs/对话框/shell/菜单/exec 的实现
│   ├── MenuBuilder.swift   菜单模板 -> NSMenu
│   ├── LocalHTTPServer.swift 环回 HTTP 服务
│   ├── SlimConfig.swift    窗口尺寸读写（其余字段留给渲染层）
│   └── SlimJSON.swift / Log.swift
└── web/
    ├── node-shim.js        Node/Electron 兼容层（核心）
    └── selftest.js         headless 自检
```

## 许可

沿用原项目 GPL-2.0。原版归 Jack / NaoTu 团队所有，本项目仅替换运行时外壳。
