import Foundation

/// 通过 networksetup 切换 macOS 系统代理。
/// 启用前会备份各网络服务原有的代理设置，关闭时原样恢复。
final class SystemProxy {

    struct ProxySetting: Codable {
        var enabled: Bool
        var server: String
        var port: Int
    }

    struct ServiceBackup: Codable {
        var service: String
        var web: ProxySetting
        var secure: ProxySetting
        var socks: ProxySetting
    }

    private let backupURL: URL

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BuddyVPN", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        backupURL = dir.appendingPathComponent("system-proxy-backup.json")
    }

    // MARK: - networksetup

    @discardableResult
    private func run(_ args: [String]) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do {
            try p.run()
        } catch {
            return (-1, error.localizedDescription)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }

    /// 所有已启用的网络服务
    func listServices() -> [String] {
        let (_, out) = run(["-listallnetworkservices"])
        var services: [String] = []
        for (i, line) in out.components(separatedBy: .newlines).enumerated() {
            let l = line.trimmingCharacters(in: .whitespaces)
            if i == 0 { continue }                 // 第一行是说明
            if l.isEmpty { continue }
            if l.hasPrefix("*") { continue }        // 星号表示已停用
            services.append(l)
        }
        return services
    }

    private func getSetting(_ kind: String, service: String) -> ProxySetting {
        let (_, out) = run(["-get\(kind)proxy", service])
        var enabled = false
        var server = ""
        var port = 0
        for line in out.components(separatedBy: .newlines) {
            let parts = line.components(separatedBy: ":")
            guard parts.count >= 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespaces)
            let value = parts[1...].joined(separator: ":").trimmingCharacters(in: .whitespaces)
            switch key {
            case "Enabled": enabled = value.lowercased() == "yes"
            case "Server": server = value
            case "Port": port = Int(value) ?? 0
            default: break
            }
        }
        return ProxySetting(enabled: enabled, server: server, port: port)
    }

    // MARK: - 启用

    /// 返回是否成功；needAdmin 为 true 表示需要管理员授权（调用方负责走 osascript）
    @discardableResult
    func enable(host: String, port: Int, useAdmin: Bool = false) -> (ok: Bool, message: String) {
        let services = listServices()
        guard !services.isEmpty else {
            return (false, "没有找到可用的网络服务")
        }

        if !useAdmin {
            // 先备份
            let backups = services.map { s in
                ServiceBackup(service: s,
                              web: getSetting("web", service: s),
                              secure: getSetting("secureweb", service: s),
                              socks: getSetting("socksfirewall", service: s))
            }
            if let data = try? JSONEncoder().encode(backups) {
                try? data.write(to: backupURL)
            }

            var failed: [String] = []
            for s in services {
                let commands = [
                    ["-setwebproxy", s, host, "\(port)"],
                    ["-setsecurewebproxy", s, host, "\(port)"],
                    ["-setsocksfirewallproxy", s, host, "\(port)"]
                ]
                for c in commands {
                    let (code, out) = run(c)
                    if code != 0 {
                        failed.append("\(s): \(out.trimmingCharacters(in: .whitespacesAndNewlines))")
                        break
                    }
                }
            }
            if failed.isEmpty {
                return (true, "已为 \(services.count) 个网络服务开启系统代理")
            }
            // 权限不足时改走管理员授权
            if failed.joined().lowercased().contains("authoriz") || failed.joined().lowercased().contains("not permitted") {
                return enable(host: host, port: port, useAdmin: true)
            }
            return (false, failed.first ?? "设置失败")
        }

        // 管理员授权：一条 osascript 一次性设置所有服务（只弹一次密码框）
        var script = ""
        for s in services {
            let q = "'\(s.replacingOccurrences(of: "'", with: "'\\''"))'"
            script += "/usr/sbin/networksetup -setwebproxy \(q) \(host) \(port); "
            script += "/usr/sbin/networksetup -setsecurewebproxy \(q) \(host) \(port); "
            script += "/usr/sbin/networksetup -setsocksfirewallproxy \(q) \(host) \(port); "
        }
        let apple = "do shell script \"\(script)\" with administrator privileges"
        let (code, out) = runAppleScript(apple)
        if code == 0 {
            return (true, "已为 \(services.count) 个网络服务开启系统代理（管理员授权）")
        }
        if out.contains("-128") {
            return (false, "已取消授权")
        }
        return (false, out.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: - 恢复

    @discardableResult
    func restore(useAdmin: Bool = false) -> (ok: Bool, message: String) {
        guard let data = try? Data(contentsOf: backupURL),
              let backups = try? JSONDecoder().decode([ServiceBackup].self, from: data),
              !backups.isEmpty else {
            return (true, "没有需要恢复的设置")
        }

        func commands(for s: ServiceBackup) -> [[String]] {
            var cmds: [[String]] = []
            if s.web.enabled, !s.web.server.isEmpty {
                cmds.append(["-setwebproxy", s.service, s.web.server, "\(s.web.port)"])
            } else {
                cmds.append(["-setwebproxystate", s.service, "off"])
            }
            if s.secure.enabled, !s.secure.server.isEmpty {
                cmds.append(["-setsecurewebproxy", s.service, s.secure.server, "\(s.secure.port)"])
            } else {
                cmds.append(["-setsecurewebproxystate", s.service, "off"])
            }
            if s.socks.enabled, !s.socks.server.isEmpty {
                cmds.append(["-setsocksfirewallproxy", s.service, s.socks.server, "\(s.socks.port)"])
            } else {
                cmds.append(["-setsocksfirewallproxystate", s.service, "off"])
            }
            return cmds
        }

        if !useAdmin {
            var failed = false
            for s in backups {
                for cmd in commands(for: s) {
                    let (code, _) = run(cmd)
                    if code != 0 { failed = true }
                }
            }
            if !failed {
                try? FileManager.default.removeItem(at: backupURL)
                return (true, "已恢复系统代理设置")
            }
            return restore(useAdmin: true)
        }

        var script = ""
        for s in backups {
            for cmd in commands(for: s) {
                let quoted = cmd.map { arg -> String in
                    arg.contains(" ") ? "'\(arg.replacingOccurrences(of: "'", with: "'\\''"))'" : arg
                }.joined(separator: " ")
                script += "/usr/sbin/networksetup \(quoted); "
            }
        }
        let apple = "do shell script \"\(script)\" with administrator privileges"
        let (code, out) = runAppleScript(apple)
        if code == 0 {
            try? FileManager.default.removeItem(at: backupURL)
            return (true, "已恢复系统代理设置（管理员授权）")
        }
        if out.contains("-128") { return (false, "已取消授权") }
        return (false, out.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// 当前是否处于「由 BuddyVPN 设置」的代理状态
    func isActive(port: Int) -> Bool {
        for s in listServices() {
            let web = getSetting("web", service: s)
            if web.enabled, web.port == port { return true }
        }
        return false
    }

    // MARK: - osascript

    private func runAppleScript(_ script: String) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do {
            try p.run()
        } catch {
            return (-1, error.localizedDescription)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }
}
