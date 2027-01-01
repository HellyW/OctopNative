import Darwin
import Foundation
import MetricKit
import os

// MARK: - Record model

/// 崩溃记录种类：MetricKit 诊断（崩溃/卡顿/其他）、未捕获异常、致命信号。
enum CrashRecordKind: String {
    case mxCrash
    case mxHang
    case mxOther
    case signal
    case exception

    var title: String {
        switch self {
        case .mxCrash: return "MX 崩溃报告"
        case .mxHang: return "MX 卡顿报告"
        case .mxOther: return "MX 诊断"
        case .signal: return "信号崩溃"
        case .exception: return "未捕获异常"
        }
    }

    var icon: String {
        switch self {
        case .mxCrash: return "exclamationmark.triangle.fill"
        case .mxHang: return "clock.badge.exclamationmark"
        case .mxOther: return "doc.text.magnifyingglass"
        case .signal: return "bolt.trianglebadge.exclamationmark"
        case .exception: return "ladybug.fill"
        }
    }

    /// 宽容解析：JSON 正文优先判定，垃圾数据回退文件名前缀。
    static func parse(fileName: String, data: Data) -> CrashRecordKind {
        if let object = try? JSONSerialization.jsonObject(with: data),
           let dict = object as? [String: Any] {
            switch dict["type"] as? String {
            case "signal": return .signal
            case "exception": return .exception
            default: break
            }
            if let crashes = dict["crashDiagnostics"] as? [Any],
               !crashes.isEmpty {
                return .mxCrash
            }
            if let hangs = dict["hangDiagnostics"] as? [Any],
               !hangs.isEmpty {
                return .mxHang
            }
            return .mxOther
        }
        if fileName.hasPrefix("signal-") { return .signal }
        if fileName.hasPrefix("exception-") { return .exception }
        return .mxOther
    }
}

struct CrashRecord: Identifiable {
    let fileName: String
    let kind: CrashRecordKind
    let date: Date
    let sizeBytes: Int

    var id: String { fileName }

    /// 文件名内嵌 epoch：`signal-1767139200.json` / `mx-1767139200-AB12CD34.json`。
    static func epoch(from fileName: String) -> Int? {
        let parts = fileName.split(separator: "-")
        guard parts.count >= 2 else { return nil }
        let digits = parts[1].prefix(while: \.isNumber)
        return Int(digits)
    }
}

// MARK: - Vault

/// 本地崩溃记录库。零第三方依赖的三层采集：
/// 1. MetricKit：`MXDiagnosticPayload`（崩溃/卡顿诊断）由系统按天批量送达，
///    `jsonRepresentation()` 原文落盘——未签名侧载环境是否送达需真机验证。
/// 2. NSException：`NSSetUncaughtExceptionHandler` 当场写完整记录。
/// 3. 致命信号（Swift fatalError/越界等 trap → SIGTRAP 等）：安装期预生成
///    JSON 模板并预开文件描述符，处理器内只做一次 `write` 后恢复默认重抛——
///    绝不在信号上下文里分配内存。
/// 记录仅存本机（Application Support/OctopCrash），不做任何上传；
/// 导出 = 汇总单个 JSONL 文件走系统分享面板。
enum CrashLogVault {
    private static let log = Logger(
        subsystem: "com.hellyw.octopnative", category: "crash")

    /// 记录文件数量上限，超出后按时间淘汰最旧。
    private static let recordCap = 60

    private static let signalPendingFileName = "signal-crash.pending"

    private static let watchedSignals: [(Int32, String)] = [
        (SIGABRT, "SIGABRT"), (SIGSEGV, "SIGSEGV"), (SIGBUS, "SIGBUS"),
        (SIGILL, "SIGILL"), (SIGFPE, "SIGFPE"), (SIGTRAP, "SIGTRAP"),
    ]

    private static var bootstrapDone = false

    /// MXMetricManager 对订阅者持弱引用，必须由本枚举持有。
    private static let subscriber = DiagnosticSubscriber()

    /// App 启动时安装一次（幂等）：滚动上一次会话的信号崩溃、装处理器、订阅 MetricKit。
    static func bootstrap() {
        guard !bootstrapDone else { return }
        bootstrapDone = true
        rolloverPendingSignalFile()
        installHandlers()
        MXMetricManager.shared.add(subscriber)
    }

    // MARK: handlers

    private static func installHandlers() {
        rebuildSignalTemplates()
        openPendingFileDescriptor()
        NSSetUncaughtExceptionHandler(crashExceptionHandler)
        for (number, _) in watchedSignals {
            signal(number, crashSignalHandler)
        }
    }

    private static func appVersionText() -> String {
        let version = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let build = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        return "\(version) (\(build))"
    }

    private static func rebuildSignalTemplates() {
        for (number, name) in watchedSignals {
            setSignalTemplate(number, templateData(signalName: name))
        }
    }

    private static func templateData(signalName: String) -> Data {
        let payload: [String: String] = [
            "type": "signal",
            "signal": signalName,
            "app": appVersionText(),
        ]
        var data =
            (try? JSONSerialization.data(withJSONObject: payload))
            ?? Data(#"{"type":"signal"}"#.utf8)
        data.append(0x0A)
        return data
    }

    private static func rolloverPendingSignalFile() {
        guard let dir = directory() else { return }
        let fm = FileManager.default
        let pending = dir.appendingPathComponent(signalPendingFileName)
        guard let attrs = try? fm.attributesOfItem(atPath: pending.path),
              let size = (attrs[.size] as? NSNumber)?.intValue, size > 0
        else { return }
        let mtime = (attrs[.modificationDate] as? Date)?
            .timeIntervalSince1970 ?? Date().timeIntervalSince1970
        let target = dir.appendingPathComponent("signal-\(Int(mtime)).json")
        try? fm.removeItem(at: target)
        do {
            try fm.moveItem(at: pending, to: target)
        } catch {
            log.error("rollover failed \((error as NSError).code)")
        }
    }

    private static func openPendingFileDescriptor() {
        if crashPendingFileDescriptor >= 0 {
            close(crashPendingFileDescriptor)
            crashPendingFileDescriptor = -1
        }
        guard let dir = directory() else { return }
        let pending = dir.appendingPathComponent(signalPendingFileName)
        // open 同步拷贝路径进内核，缓冲区用完即弃——无需跨调用保活。
        let pathBuffer = Array(pending.path.utf8CString)
        pathBuffer.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            crashPendingFileDescriptor = open(
                base, O_WRONLY | O_CREAT | O_TRUNC, mode_t(0o644))
        }
    }

    // MARK: writers（MetricKit 送达队列 / 异常处理器内调用）

    static func writeMXPayload(_ data: Data) {
        let epoch = Int(Date().timeIntervalSince1970)
        let suffix = UUID().uuidString.prefix(8)
        writeFile("mx-\(epoch)-\(suffix).json", data)
    }

    static func writeExceptionRecord(_ exception: NSException) {
        var payload: [String: Any] = [
            "type": "exception",
            "name": exception.name.rawValue,
            "time": Int(Date().timeIntervalSince1970),
            "app": appVersionText(),
            "stack": exception.callStackSymbols,
        ]
        if let reason = exception.reason {
            payload["reason"] = reason
        }
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload)
        else { return }
        writeFile(
            "exception-\(Int(Date().timeIntervalSince1970)).json", data)
    }

    private static func writeFile(_ fileName: String, _ data: Data) {
        guard let dir = directory() else { return }
        do {
            try data.write(
                to: dir.appendingPathComponent(fileName), options: .atomic)
            pruneOldRecords()
        } catch {
            log.error("write failed \((error as NSError).code)")
        }
    }

    // MARK: storage

    private static func directory() -> URL? {
        let fm = FileManager.default
        guard var url = fm.urls(
            for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        url.appendPathComponent("OctopCrash")
        do {
            try fm.createDirectory(
                at: url, withIntermediateDirectories: true)
            return url
        } catch {
            log.error("mkdir failed \((error as NSError).code)")
            return nil
        }
    }

    static func listRecords() -> [CrashRecord] {
        guard let dir = directory() else { return [] }
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        let records = names
            .filter { name in
                name.hasSuffix(".json")
                    && (name.hasPrefix("mx-") || name.hasPrefix("signal-")
                        || name.hasPrefix("exception-"))
            }
            .compactMap { name -> CrashRecord? in
                let url = dir.appendingPathComponent(name)
                guard let attrs = try? fm.attributesOfItem(atPath: url.path)
                else { return nil }
                let date = (attrs[.modificationDate] as? Date)
                    ?? Date.distantPast
                let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
                let data = (try? Data(contentsOf: url)) ?? Data()
                return CrashRecord(
                    fileName: name,
                    kind: CrashRecordKind.parse(fileName: name, data: data),
                    date: date,
                    sizeBytes: size)
            }
        // 时间倒序；同刻按文件名稳定排序。
        return records.sorted {
            ($0.date, $1.fileName) > ($1.date, $0.fileName)
        }
    }

    private static func pruneOldRecords() {
        let records = listRecords()
        guard records.count > recordCap, let dir = directory() else { return }
        let fm = FileManager.default
        for record in records.suffix(records.count - recordCap) {
            try? fm.removeItem(at: dir.appendingPathComponent(record.fileName))
        }
    }

    static func clearAll() {
        guard let dir = directory() else { return }
        let fm = FileManager.default
        for record in listRecords() {
            try? fm.removeItem(at: dir.appendingPathComponent(record.fileName))
        }
    }

    /// 汇总全部记录为单个 JSONL 文件（时间正序，一行一条），供分享面板导出。
    /// 固定文件名覆盖写，不在临时目录反复堆积。
    static func exportReport() -> URL? {
        let records = listRecords().sorted { $0.date < $1.date }
        guard !records.isEmpty, let dir = directory() else { return nil }
        var combined = Data()
        for record in records {
            if let data = try? Data(
                contentsOf: dir.appendingPathComponent(record.fileName)) {
                var line = data
                if line.last != 0x0A { line.append(0x0A) }
                combined.append(line)
            }
        }
        guard !combined.isEmpty else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("octop-crash-export.jsonl")
        do {
            try combined.write(to: url, options: .atomic)
            return url
        } catch {
            log.error("export failed \((error as NSError).code)")
            return nil
        }
    }
}

// MARK: - Process-level handlers（文件级全局，供 C 函数指针调用）

/// 信号处理器上下文要求零分配——模板与路径缓冲均在安装期预生成，
/// 处理器内仅一次 `write`，随后恢复默认处置并重抛（iOS 仍生成系统 .ips）。
private var crashTemplateAbort = Data()
private var crashTemplateSegv = Data()
private var crashTemplateBus = Data()
private var crashTemplateIll = Data()
private var crashTemplateFpe = Data()
private var crashTemplateTrap = Data()
private var crashPendingFileDescriptor: Int32 = -1

private func setSignalTemplate(_ number: Int32, _ data: Data) {
    switch number {
    case SIGABRT: crashTemplateAbort = data
    case SIGSEGV: crashTemplateSegv = data
    case SIGBUS: crashTemplateBus = data
    case SIGILL: crashTemplateIll = data
    case SIGFPE: crashTemplateFpe = data
    case SIGTRAP: crashTemplateTrap = data
    default: break
    }
}

private func crashTemplateBytes(for number: Int32) -> Data? {
    switch number {
    case SIGABRT: return crashTemplateAbort
    case SIGSEGV: return crashTemplateSegv
    case SIGBUS: return crashTemplateBus
    case SIGILL: return crashTemplateIll
    case SIGFPE: return crashTemplateFpe
    case SIGTRAP: return crashTemplateTrap
    default: return nil
    }
}

private func crashSignalHandler(_ number: Int32) {
    let fd = crashPendingFileDescriptor
    if fd >= 0, let bytes = crashTemplateBytes(for: number) {
        bytes.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                _ = write(fd, base, raw.count)
            }
        }
    }
    signal(number, SIG_DFL)
    raise(number)
}

private func crashExceptionHandler(_ exception: NSException) {
    CrashLogVault.writeExceptionRecord(exception)
    // 卸载自身再重抛：不递归进本处理器，交回系统默认流程生成 .ips，
    // 与信号路径「恢复默认处置 + raise」对称。
    NSSetUncaughtExceptionHandler(nil)
    exception.raise()
}

// MARK: - MetricKit subscriber

/// 系统按天批量送达诊断报告；标准指标（MXMetricPayload）不收集。
private final class DiagnosticSubscriber: NSObject, MXMetricManagerSubscriber {
    func didReceive(_ payloads: [MXMetricPayload]) {
        // 标准指标不落盘
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            CrashLogVault.writeMXPayload(payload.jsonRepresentation())
        }
    }
}
