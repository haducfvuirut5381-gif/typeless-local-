import Foundation

@MainActor
final class EngineManager: ObservableObject {
    @Published var health: EngineHealth?
    @Published var isConnected = false
    @Published var isStarting = false
    @Published var logs: [String] = []

    private var serverProcess: Process?
    private var healthTimer: Timer?
    private var port: Int = 18765
    private var startedByUs = false

    var baseURL: URL {
        URL(string: "http://127.0.0.1:\(port)")!
    }

    func start(settings: AppSettings) {
        self.port = settings.serverPort
        startHealthPolling()

        Task {
            if await fetchHealth() != nil {
                appendLog("检测到本地引擎已在端口 \(port) 运行")
                await syncConfig(settings: settings)
                return
            }
            launchLocalProcess(settings: settings)
        }
    }

    func restart(settings: AppSettings) {
        stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            self.start(settings: settings)
        }
    }

    func stop() {
        healthTimer?.invalidate()
        healthTimer = nil
        if let proc = serverProcess, proc.isRunning {
            appendLog("正在停止本地推理引擎...")
            proc.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.0) {
                if proc.isRunning {
                    proc.interrupt()
                }
            }
        }
        serverProcess = nil
        startedByUs = false
        isConnected = false
        isStarting = false
    }

    private func resolveEngineDirectory() -> URL? {
        let fm = FileManager.default
        let candidates: [URL?] = [
            // 1. Inside .app bundle Resources/engine (symlink or folder)
            Bundle.main.resourceURL?.appendingPathComponent("engine"),
            // 2. Next to .app bundle (e.g. build/TypelessLocal.app -> ../engine)
            Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("engine"),
            Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("engine"),
            // 3. Running via swift run inside macos/.build/...
            URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("engine"),
            URL(fileURLWithPath: fm.currentDirectoryPath).deletingLastPathComponent().appendingPathComponent("engine"),
            // 4. Default project location
            URL(fileURLWithPath: "/Users/peter/.gemini/antigravity/scratch/typeless-local/engine")
        ]

        for candidate in candidates.compactMap({ $0 }) {
            let resolved = candidate.resolvingSymlinksInPath()
            let serverFile = resolved.appendingPathComponent("server.py")
            if fm.fileExists(atPath: serverFile.path) {
                return resolved
            }
        }
        return nil
    }

    private func launchLocalProcess(settings: AppSettings) {
        guard let engineDir = resolveEngineDirectory() else {
            appendLog("❌ 未找到 engine/server.py 目录")
            return
        }

        let venvPython = engineDir.appendingPathComponent(".venv/bin/python")
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: venvPython.path) else {
            appendLog("❌ 未找到 Python 虚拟环境：\(venvPython.path)")
            return
        }

        isStarting = true
        appendLog("启动本地 MLX 推理引擎：\(engineDir.path)")

        let process = Process()
        process.currentDirectoryURL = engineDir
        process.executableURL = venvPython
        var args = [
            "server.py",
            "--host", "127.0.0.1",
            "--port", "\(settings.serverPort)",
            "--asr-model", settings.asrModel,
            "--polish-model", settings.polishModel,
            "--preload-polish", settings.polishEnabled ? "1" : "0"
        ]
        if settings.useHFMirror {
            args.append("--use-hf-mirror")
        }
        process.arguments = args

        var env = ProcessInfo.processInfo.environment
        env["PYTHONUNBUFFERED"] = "1"
        if settings.useHFMirror {
            env["HF_ENDPOINT"] = "https://hf-mirror.com"
        } else {
            env.removeValue(forKey: "HF_ENDPOINT")
        }
        process.environment = env

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let line = String(data: data, encoding: .utf8) else { return }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                Task { @MainActor in
                    for subline in trimmed.components(separatedBy: .newlines) {
                        self?.appendLog(subline)
                    }
                }
            }
        }

        process.terminationHandler = { [weak self] proc in
            Task { @MainActor in
                self?.appendLog("引擎进程已退出 (code \(proc.terminationStatus))")
                self?.isStarting = false
                self?.isConnected = false
            }
        }

        do {
            try process.run()
            self.serverProcess = process
            self.startedByUs = true
        } catch {
            isStarting = false
            appendLog("❌ 启动引擎失败：\(error.localizedDescription)")
        }
    }

    private func startHealthPolling() {
        healthTimer?.invalidate()
        healthTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                _ = await self?.fetchHealth()
            }
        }
    }

    @discardableResult
    func fetchHealth() async -> EngineHealth? {
        let url = baseURL.appendingPathComponent("health")
        var req = URLRequest(url: url)
        req.timeoutInterval = 2.0

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                isConnected = false
                return nil
            }
            let decoded = try JSONDecoder().decode(EngineHealth.self, from: data)
            self.health = decoded
            self.isConnected = true
            self.isStarting = false
            return decoded
        } catch {
            self.isConnected = false
            return nil
        }
    }

    func syncConfig(settings: AppSettings) async {
        let url = baseURL.appendingPathComponent("config")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 10

        let payload: [String: Any] = [
            "asr_model": settings.asrModel,
            "polish_model": settings.polishModel,
            "use_hf_mirror": settings.useHFMirror
        ]

        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        _ = try? await URLSession.shared.data(for: req)
        _ = await fetchHealth()
    }

    func triggerPreload(includePolish: Bool) async {
        let url = baseURL.appendingPathComponent("preload")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 10
        let payload: [String: Any] = ["include_polish": includePolish]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        _ = try? await URLSession.shared.data(for: req)
        _ = await fetchHealth()
    }

    func transcribe(
        audioURL: URL,
        settings: AppSettings
    ) async throws -> TranscribeResponse {
        let url = baseURL.appendingPathComponent("transcribe")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 300 // Allow initial model download on first run

        let payload: [String: Any] = [
            "audio_path": audioURL.path,
            "language": settings.languageMode.rawValue,
            "polish": settings.polishEnabled,
            "polish_style": settings.polishStyle.rawValue,
            "hotwords": settings.hotwords
        ]

        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await URLSession.shared.data(for: req)

        guard let http = response as? HTTPURLResponse else {
            throw NSError(domain: "EngineManager", code: -1, userInfo: [NSLocalizedDescriptionKey: "无效响应"])
        }

        if http.statusCode != 200 {
            let body = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw NSError(domain: "EngineManager", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: body])
        }

        return try JSONDecoder().decode(TranscribeResponse.self, from: data)
    }

    func polishText(text: String, style: PolishStyle, hotwords: [String]) async throws -> (text: String, ms: Int) {
        let url = baseURL.appendingPathComponent("polish")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 120

        let payload: [String: Any] = [
            "text": text,
            "polish_style": style.rawValue,
            "hotwords": hotwords
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let body = String(data: data, encoding: .utf8) ?? "润色失败"
            throw NSError(domain: "EngineManager", code: -1, userInfo: [NSLocalizedDescriptionKey: body])
        }

        struct PolishResp: Codable {
            let text: String
            let polish_ms: Int
        }
        let decoded = try JSONDecoder().decode(PolishResp.self, from: data)
        return (decoded.text, decoded.polish_ms)
    }

    func appendLog(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let stamped = "[\(formatter.string(from: Date()))] \(message)"
        logs.append(stamped)
        if logs.count > 250 {
            logs.removeFirst(logs.count - 250)
        }
    }
}
