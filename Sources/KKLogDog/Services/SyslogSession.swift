import Foundation
import Darwin
import LogDogCore

/// 管理一个 idevicesyslog 子进程：
/// - 在伪终端(PTY)里运行，让它按行刷新输出（管道会被 4KB 块缓冲，日志会"卡一下才出来"）
/// - 后台串行队列解析，批量回调
/// - 子进程意外退出自动重启（退避 1s → 5s）
/// - idevicesyslog 本身会在设备断开后等待并自动重连，日志不会丢
final class SyslogSession: @unchecked Sendable {
    enum State: Equatable, Sendable {
        case starting
        case running
        case waiting(String)
        case failed(String)
        case stopped
    }

    let udid: String
    let network: Bool

    /// 在解析队列回调
    var onEntries: (@Sendable ([LogEntry]) -> Void)?
    var onState: (@Sendable (State) -> Void)?
    var onDeviceStatus: (@Sendable (_ connected: Bool) -> Void)?

    private let queue = DispatchQueue(label: "kk.logdog.syslog", qos: .userInitiated)
    private let decoder = SyslogStreamDecoder()
    private var process: Process?
    private var source: DispatchSourceRead?
    private var errSource: DispatchSourceRead?
    private var flushItem: DispatchWorkItem?
    private var stopped = false
    private var restartDelay: TimeInterval = 1
    private var generation = 0
    private var readBuffer = [UInt8](repeating: 0, count: 256 * 1024)
    private var stderrCarry = ""

    init(udid: String, network: Bool) {
        self.udid = udid
        self.network = network
    }

    func start() {
        queue.async { self.stopped = false; self.launch() }
    }

    func stop() {
        queue.async {
            self.stopped = true
            self.generation += 1
            self.teardown(terminate: true)
            if let p = self.decoder.flush() { self.onEntries?([p]) }
            self.onState?(.stopped)
        }
    }

    // MARK: - 子进程

    private func launch() {
        guard !stopped else { return }
        guard let path = ToolLocator.find("idevicesyslog") else {
            onState?(.failed("未找到 idevicesyslog（App 内置工具缺失，请重新下载安装）"))
            scheduleRestart(after: 5)
            return
        }
        onState?(.starting)

        var master: Int32 = -1
        var slave: Int32 = -1
        var ws = winsize(ws_row: 50, ws_col: 1000, ws_xpixel: 0, ws_ypixel: 0)
        guard openpty(&master, &slave, nil, nil, &ws) == 0 else {
            onState?(.failed("openpty 失败：\(String(cString: strerror(errno)))"))
            scheduleRestart(after: 3)
            return
        }
        // 原始模式：不做 \n → \r\n 转换、不回显
        var t = termios()
        tcgetattr(slave, &t)
        cfmakeraw(&t)
        tcsetattr(slave, TCSANOW, &t)
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        var args = ["-u", udid]
        if network { args.append("-n") }
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle(fileDescriptor: slave, closeOnDealloc: false)
        let errPipe = Pipe()
        p.standardError = errPipe

        generation += 1
        let gen = generation
        p.terminationHandler = { [weak self] proc in
            guard let self else { return }
            self.queue.async {
                guard gen == self.generation else { return }
                self.handleExit(status: proc.terminationStatus)
            }
        }

        do {
            try p.run()
        } catch {
            close(master); close(slave)
            onState?(.failed("无法启动 idevicesyslog：\(error.localizedDescription)"))
            scheduleRestart(after: 3)
            return
        }
        close(slave) // 子进程已持有
        process = p

        // stdout（PTY master）
        let src = DispatchSource.makeReadSource(fileDescriptor: master, queue: queue)
        src.setEventHandler { [weak self] in self?.readMaster(master, gen: gen) }
        src.setCancelHandler { close(master) }
        source = src
        src.resume()

        // stderr：用于显示连接/配对错误
        let efd = errPipe.fileHandleForReading.fileDescriptor
        let esrc = DispatchSource.makeReadSource(fileDescriptor: efd, queue: queue)
        esrc.setEventHandler { [weak self] in
            guard let self else { return }
            var buf = [UInt8](repeating: 0, count: 4096)
            let n = read(efd, &buf, buf.count)
            if n <= 0 { self.errSource?.cancel(); self.errSource = nil; return }
            self.handleStderr(String(decoding: buf[0..<n], as: UTF8.self))
        }
        esrc.setCancelHandler { _ = errPipe }
        errSource = esrc
        esrc.resume()
    }

    private func readMaster(_ fd: Int32, gen: Int) {
        guard gen == generation else { return }
        let n = readBuffer.withUnsafeMutableBytes { read(fd, $0.baseAddress!, $0.count) }
        if n <= 0 {
            // EOF / EIO：子进程退出，terminationHandler 负责重启
            source?.cancel()
            source = nil
            return
        }
        restartDelay = 1
        let now = Date().timeIntervalSince1970
        let events = readBuffer.withUnsafeBytes { decoder.feed(UnsafeRawBufferPointer(rebasing: $0[0..<n]), hostTime: now) }
        for ev in events {
            switch ev {
            case .entries(let es):
                onEntries?(es)
                onStateRunningOnce()
            case .status(let connected, _):
                onDeviceStatus?(connected)
                reportedRunning = connected
                if connected { lastErrorText = nil }
                onState?(connected ? .running : .waiting("设备已断开，等待重新连接…"))
            }
        }
        // 空闲 60ms 后把暂存的最后一条（可能还有多行后续）交出去
        flushItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, let p = self.decoder.flush() else { return }
            self.onEntries?([p])
        }
        flushItem = item
        queue.asyncAfter(deadline: .now() + .milliseconds(60), execute: item)
    }

    private var reportedRunning = false
    private func onStateRunningOnce() {
        if !reportedRunning {
            reportedRunning = true
            lastErrorText = nil
            onState?(.running)
        }
    }

    /// 最近一次展示的错误（避免重复刷屏）
    private var lastErrorText: String?
    private var lastErrorTime: Date = .distantPast

    private func handleStderr(_ text: String) {
        stderrCarry += text
        while let r = stderrCarry.range(of: "\n") {
            let line = stderrCarry[..<r.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            stderrCarry.removeSubrange(..<r.upperBound)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("Waiting for device") {
                reportedRunning = false
                onState?(.waiting("等待设备连接…"))
                continue
            }
            // "Could not start logger" 只是笼统的结果，真正原因在它前面的 ERROR 行
            if line.hasPrefix("Could not start logger"), lastErrorText != nil,
               Date().timeIntervalSince(lastErrorTime) < 5 {
                continue
            }
            guard let msg = DeviceErrors.translate(line) else { continue }
            reportedRunning = false
            onState?(.failed(msg))
            if msg != lastErrorText || Date().timeIntervalSince(lastErrorTime) > 30 {
                // 同时作为标记行写进日志，带原始输出，方便排查
                let detail = msg == line ? msg : "\(msg)\n原始输出：\(line)"
                onEntries?([.marker("⚠️ " + detail)])
            }
            lastErrorText = msg
            lastErrorTime = Date()
        }
        if stderrCarry.count > 8192 { stderrCarry = "" }
    }

    private func handleExit(status: Int32) {
        teardown(terminate: false)
        if let p = decoder.flush() { onEntries?([p]) }
        guard !stopped else { return }
        if let err = lastErrorText, Date().timeIntervalSince(lastErrorTime) < 10 {
            // 保留真正的错误原因，只补充“正在重试”
            onState?(.failed("\(err)（\(Int(restartDelay)) 秒后重试）"))
        } else {
            onState?(.waiting("idevicesyslog 已退出（\(status)），\(Int(restartDelay)) 秒后重启…"))
        }
        scheduleRestart(after: restartDelay)
        restartDelay = min(restartDelay * 2, 5)
    }

    private func scheduleRestart(after delay: TimeInterval) {
        let gen = generation
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.stopped, gen == self.generation, self.process == nil else { return }
            self.launch()
        }
    }

    private func teardown(terminate: Bool) {
        flushItem?.cancel()
        flushItem = nil
        source?.cancel()
        source = nil
        errSource?.cancel()
        errSource = nil
        reportedRunning = false
        if let p = process {
            p.terminationHandler = nil
            if terminate && p.isRunning {
                p.terminate()
                // 1 秒后仍未退出则强杀
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                    if p.isRunning { kill(p.processIdentifier, SIGKILL) }
                }
            }
        }
        process = nil
    }
}
