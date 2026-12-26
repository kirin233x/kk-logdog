# KK LogDog 🐶

> 在 Mac 上看 iPhone 的实时日志，用起来像 Android Studio 的 Logcat：拔线不丢日志，百万行不卡，过滤语法和 Logcat 一样。下载 DMG 就能用，不用装 Homebrew。

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-555) ![Swift](https://img.shields.io/badge/Swift-SwiftUI%20%2B%20AppKit-F05138) ![Universal](https://img.shields.io/badge/arm64%20%2B%20x86__64-universal-blue)

**English:** A Logcat-style live log viewer for iPhone, for macOS. Logs survive unplugging, a million lines stay smooth, and filtering works like the new Android Studio Logcat. The DMG bundles libimobiledevice, so there is nothing else to install.

<!-- 截图占位：放一张带过滤和高亮的主界面截图到 docs/screenshot.png 后取消下一行注释 -->
<!-- ![KK LogDog 主界面](docs/screenshot.png) -->

## 为什么做

做过 Android 的人习惯了 Logcat：插上手机就能看日志，边输边筛。iOS 这边要么开 Xcode，要么用控制台 App，拔一次线就得重来。LogDog 把 Logcat 的体验搬到 iOS 上。

## 功能


- 📱 **插拔不丢日志**：iPhone 断开后日志全部保留，重新连上自动继续采集，不用重新编译、不用重开 Xcode
- 🔎 **强大的动态过滤**：关键字 / 正则 / 进程 / 包名 / PID / 级别 / 时间，边输边筛，支持排除
- 📦 **按 App 包名筛选**：左侧边栏列出设备上安装的 App 和日志里出现的进程，点一下只看它，⌘ 点击多选
- 🔦 **⌘F 查找**：在当前结果里查找关键字/正则，橙色高亮所有命中，回车 / ⌘G 逐个跳转，显示「3 / 57」
- ⚡ **高性能**：百万行不卡顿，后台多线程并行过滤，表格只渲染可见行
- 🗂 **导出 App 数据**：把 App 的沙盒（Documents / Library / tmp）导出到 Mac，类似 `ios-deploy --download`
- 💾 **导出 / 导入**：导出筛选结果或全部日志（文本 / JSON Lines），也能把导出文件或 idevicesyslog 原始输出再导入分析
- 🎨 **现代 macOS 界面**：侧边栏 + 右侧检查器、深浅色自适应、级别徽章、进程名按颜色区分、错误行着色

## 技术栈

| 部分 | 选型 | 原因 |
|---|---|---|
| UI 外壳 | SwiftUI | 原生、轻量，工具栏/弹窗/设置写起来快 |
| 日志表格 | AppKit `NSTableView` | 行复用 + 固定行高，只渲染可见行；追加时 `noteNumberOfRowsChanged`，百万行也流畅（SwiftUI `List`/`Table` 做不到） |
| 设备通信 | 内置 `idevicesyslog`（libimobiledevice，静态编译进 App） | 成熟稳定，新版走 os_trace_relay，带微秒时间戳；用户无需安装任何依赖 |
| 插拔检测 | 直连 `/var/run/usbmuxd` socket 的 Listen 协议 | 事件驱动，零轮询 |
| 存储 | 分块追加存储（8192 行/块） | 快照只复制块索引，后台过滤与前台追加互不阻塞；超容量整块淘汰 |
| 过滤 | 字节级解析 + 字节级子串匹配，`concurrentPerform` 并行 | 不用正则解析行，百万行全量重筛在几百毫秒内 |

App 体积只有几 MB，无任何第三方 Swift 依赖。

## 安装（下载 DMG 即可，无需安装任何其他东西）

App 已**内置** `idevicesyslog / ideviceinfo / idevice_id / idevicepair / afcclient / ideviceinstaller`（CI 从源码编译，arm64 + x86_64 通用，只依赖系统库和一同打包的 OpenSSL）。App 需要 macOS 14 及以上，不需要 Homebrew。

1. 打开仓库的 **Actions** → 最新一次 `build` → 底部 Artifacts 下载 `KKLogDog-xxx-dmg`（GitHub 会套一层 zip，解压得到 `.dmg`）
   - 或者推送一个 `v*` 标签（如 `v1.0.0`），CI 会自动创建 **Release** 并直接附上 `.dmg`
2. 打开 DMG，把 KKLogDog 拖到「应用程序」
3. 因为是 ad-hoc 自签名，首次打开前在终端执行一次：
   ```bash
   xattr -cr /Applications/KKLogDog.app
   ```
   （或 系统设置 → 隐私与安全性 → 仍要打开）
4. 数据线连接 iPhone，手机上点「信任此电脑」

没有设备也可以先试用界面：`open /Applications/KKLogDog.app --args --demo`

### 本地构建（可选）

```bash
make dmg      # 从源码编译内置工具（首次约 5~10 分钟）→ 通用 App → build/KKLogDog-x.y.z.dmg
make app      # 只构建 App；没有 build/tools 时会使用 Homebrew 安装的 libimobiledevice
```

内置工具的版本：libimobiledevice 1.4.0（含 os_trace 内存泄漏修复补丁）、ideviceinstaller 1.2.0、libplist 2.8.1、libusbmuxd 2.1.1、libimobiledevice-glue 1.3.3、libtatsu 1.1.1、OpenSSL 3.5.10、libzip 1.12.1。

## 过滤语法

在顶部输入框输入（与 Android Studio 新版 Logcat 类似）：

| 写法 | 含义 |
|---|---|
| `network error` | 消息/进程/镜像同时包含这两个词 |
| `"load failed"` | 短语 |
| `/err(or)?\s+\d+/` | 正则 |
| `proc:MyApp` | 进程名包含（多个 `proc:` 之间是 OR） |
| `proc=MyApp` | 进程名完全相等 |
| `proc~^My` | 进程名正则 |
| `msg:` / `msg~` | 只匹配消息 |
| `image:CFNetwork` | 镜像/库（`进程(镜像)[pid]` 括号里的部分） |
| `pid:1234` | PID |
| `level:w` / `level=e` | 最低级别 Warning / 只看 Error（d i n w e f） |
| `age:5m` | 最近 5 分钟（s/m/h/d） |
| `-xxx` | 任意条件前加 `-` 表示排除，如 `-proc:kernel` |

不同字段之间是 AND。右侧 `Aa` 切换大小写敏感，`.*` 让普通关键字也按正则处理。

**右键日志行**可以一键：只看此进程 / 排除此进程 / 只看或排除 PID / 排除镜像 / 设置级别。

## 导出 App 数据（沙盒）

入口：侧边栏右键某个应用 →「导出 App 数据（沙盒）…」，或右上角导出按钮 → 「导出 App 数据」子菜单，或在侧边栏选中一个应用后按 ⌥⌘E。

- **开发签名（Development）的包**：导出完整沙盒（Documents / Library / tmp）。
- **开启了「文件共享」（`UIFileSharingEnabled`）的包**：只能导出 Documents。
- **Ad-hoc / TestFlight / App Store 包**：系统不允许读取（没有 `get-task-allow`），会直接提示失败；除非包里开启了文件共享。

个别文件读不出来时会跳过并继续，结束后显示失败的文件数。

## 快捷键

| 快捷键 | 功能 |
|---|---|
| ⌘F | 查找（高亮 + 跳转，不隐藏其它行） |
| ⌘G / ⇧⌘G（或查找框里 回车 / ⇧回车） | 下一个 / 上一个匹配 |
| Esc | 关闭查找 |
| ⌘L | 聚焦过滤框 |
| ⌘K | 清空 |
| ⌘P | 暂停/继续显示（后台继续采集） |
| ⌘↓ | 跳到最新并自动滚动 |
| ⌘1…⌘6 | 最低级别 Debug…Fault |
| ⌘⌥R | 重置所有过滤 |
| ⌘R | 重启采集 |
| ⌘S / ⇧⌘S | 导出筛选结果 / 全部 |
| ⌘O | 导入日志文件 |
| ⌥⌘E | 导出侧边栏选中应用的 App 数据 |
| ⌘C | 复制选中行 |

向上滚动会自动停止跟随，滚回底部（或点状态栏「跳到最新」）恢复。

## 项目结构

```
Sources/
  LogDogCore/            纯 Foundation，可单测
    SyslogParser.swift   字节级解析 idevicesyslog 输出（新旧两种格式、ANSI、vis 编码中文、多行消息）
    LogFilter.swift      查询语法 → 编译后的线程安全匹配器 + 高亮
    LogStore.swift       分块存储 + 并行过滤
    LogExporter.swift    导出/导入
  KKLogDog/              macOS App
    Services/            usbmuxd 监听、idevicesyslog(PTY) 会话、App 列表
    Model/AppModel.swift 批量收件（50ms 合并一次刷新）、增量过滤、后台重筛
    Views/               SwiftUI 界面 + NSTableView 日志表格
Tests/                   解析/过滤/存储单元测试
```

## 常见问题

- **一直显示「等待设备连接」**：换根数据线 / 换个 USB 口；未信任时手机上会弹「信任此电脑」。
- **提示「设备已锁定」「请点信任」等**：按提示解锁 iPhone 或在手机上点信任，App 会自动重试，无需重启。具体原因也会作为一行 ⚠️ 标记写进日志。
- **想用自己的 libimobiledevice 版本**：在 设置（⌘,）里填写工具目录，例如 `/opt/homebrew/bin`，会优先于内置版本。
- **App 列表为空**：多半是设备还没信任，信任后点侧边栏「应用」旁的刷新按钮；不影响按进程名筛选（侧边栏「进程」分组）。
