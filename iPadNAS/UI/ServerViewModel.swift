import Foundation
import Combine
import UIKit

final class ServerViewModel: ObservableObject {
    let storage = StorageManager()
    let auth = AuthManager()
    private lazy var server = NASServer(storage: storage, auth: auth)

    @Published var isRunning = false
    @Published var port: Int = 8080
    @Published var localIP: String = NetworkInfo.localIPv4Address() ?? "Wi-Fi 확인 필요"
    @Published var activeConnections: Int = 0
    @Published var stats = StorageStatsDTO(totalBytes: 0, availableBytes: 0, usedByDeviceBytes: 0, usedByNASBytes: 0, usedByTrashBytes: 0)
    @Published var logs: [ServerLogEntry] = []
    @Published var isPasswordConfigured = false
    @Published var keepScreenAwake = true
    @Published var isDimMode = false
    @Published var batteryLevel: Float = -1
    @Published var batteryState: UIDevice.BatteryState = .unknown

    private var timer: Timer?

    init() {
        isPasswordConfigured = auth.isPasswordConfigured
        UIDevice.current.isBatteryMonitoringEnabled = true
        refreshDeviceInfo()

        server.onLog = { [weak self] message in
            DispatchQueue.main.async {
                self?.appendLog(message)
            }
        }
        server.onStateChange = { [weak self] running, port in
            DispatchQueue.main.async {
                self?.isRunning = running
                self?.port = port
                self?.refreshDeviceInfo()
            }
        }
        server.onActiveConnectionsChange = { [weak self] count in
            DispatchQueue.main.async {
                self?.activeConnections = count
            }
        }

        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            self?.refreshDeviceInfo()
        }
    }

    deinit {
        timer?.invalidate()
        server.stop()
    }

    var localURLString: String {
        "http://\(localIP):\(port)"
    }

    var bonjourURLString: String {
        "http://iPadNAS.local:\(port)"
    }

    func startServerIfEnabled() {
        if !isRunning {
            startServer()
        }
    }

    func startServer() {
        do {
            try server.start(port: UInt16(max(1024, min(65535, port))))
            refreshDeviceInfo()
        } catch {
            appendLog("서버 시작 실패: \(error.localizedDescription)")
        }
    }

    func stopServer() {
        server.stop()
    }

    func toggleServer() {
        if isRunning { stopServer() } else { startServer() }
    }

    func setAdminPassword(_ newPassword: String) {
        auth.setPassword(newPassword)
        isPasswordConfigured = true
        appendLog("관리자 비밀번호가 설정(변경)되었습니다.")
    }

    func revokeAllSessions() {
        auth.revokeAllSessions()
        appendLog("모든 로그인 세션을 만료시켰습니다.")
    }

    func refreshDeviceInfo() {
        localIP = NetworkInfo.localIPv4Address() ?? "Wi-Fi 연결 없음"
        stats = storage.storageStats()
        batteryLevel = UIDevice.current.batteryLevel
        batteryState = UIDevice.current.batteryState
    }

    func appendLog(_ message: String) {
        logs.insert(ServerLogEntry(timestamp: Date(), message: message), at: 0)
        if logs.count > 100 {
            logs.removeLast(logs.count - 100)
        }
    }
}
