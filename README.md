# KK LogDog 🐶

一个只在 macOS 上用的 **iOS 实时日志查看器**，体验对标 Android Studio 的 Logcat：

- 📱 **插拔不丢日志**：iPhone 断开后日志全部保留，重新连上自动继续采集，不用重新编译、不用重开 Xcode
- 🔎 **强大的动态过滤**：关键字 / 正则 / 进程 / 包名 / PID / 级别 / 时间，边输边筛，支持排除
- 📦 **按 App 包名筛选**：读取设备上安装的 App，选包名即可只看该 App 的日志
- ⚡ **高性能**：百万行不卡顿，后台多线程并行过滤，表格只渲染可见行
- 💾 **导出 / 导入**：导出筛选结果或全部日志（文本 / JSON Lines），也能把导出文件或 idevicesyslog 原始输出再导入分析
- 🎨 **好看**：深浅色自适应、级别徽章、进程名按颜色区分、错误行着色、匹配高亮

## 技术栈

| 部分 | 选型 | 原因 |
|---|---|---|
| UI 外壳 | SwiftUI | 原生、轻量，工具栏/弹窗/设置写起来快 |
| 日志表格 | AppKit `NSTableView` | 行复用 + 固定行高，只渲染可见行；追加时 `noteNumberOfRowsChanged`，百万行也流畅（SwiftUI `List`/`Table` 做不到） |
| 设备通信 | `idevicesyslog`（libimobiledevice） | 成熟稳定，新版走 os_trace_relay，带微秒时间戳 |
| 插拔检测 | 直连 `/var/run/usbmuxd` socket 的 Listen 协议 | 事件驱动，零轮询 |
| 存储 | 分块追加存储（8192 行/块） | 快照只复制块索引，后台过滤与前台追加互不阻塞；超容量整块淘汰 |
| 过滤 | 字节级解析 + 字节级子串匹配，`concurrentPerform` 并行 | 不用正则解析行，百万行全量重筛在几百毫秒内 |

App 体积只有几 MB，无任何第三方 Swift 依赖。

## 安装

```bash
# 1. 依赖（idevicesyslog / ideviceinfo / ideviceinstaller）
brew install libimobiledevice ideviceinstaller

# 2. 构建（需要 Xcode 或 Command Line Tools，macOS 13+）
make app          # 生成 build/KKLogDog.app（本机架构，已 ad-hoc 签名）
make install      # 拷贝到 /Applications
```

也可以直接从 GitHub Actions 的构建产物下载 `KKLogDog.zip`（通用二进制）。因为是 ad-hoc 签名，首次打开前执行：

```bash
xattr -cr /Applications/KKLogDog.app
```

> 第一次连接 iPhone 需要在手机上点「信任此电脑」。

没有设备也可以先试用界面：`open build/KKLogDog.app --args --demo`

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

## 快捷键

| 快捷键 | 功能 |
|---|---|
| ⌘F | 聚焦过滤框 |
| ⌘K | 清空 |
| ⌘P | 暂停/继续显示（后台继续采集） |
| ⌘↓ | 跳到最新并自动滚动 |
| ⌘1…⌘6 | 最低级别 Debug…Fault |
| ⌘⌥R | 重置所有过滤 |
| ⌘R | 重启采集 |
| ⌘S / ⇧⌘S | 导出筛选结果 / 全部 |
| ⌘O | 导入日志文件 |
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

- **一直显示「等待设备连接」**：确认 `idevice_id -l` 能列出设备；未信任时手机上会弹「信任此电脑」。
- **找不到 idevicesyslog**：在 设置（⌘,）里填写工具目录，例如 `/opt/homebrew/bin`。
- **App 列表为空**：需要 `ideviceinstaller`；没有也不影响按进程名筛选（「日志中的进程」页）。
