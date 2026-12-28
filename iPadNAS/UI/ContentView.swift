import SwiftUI
import UIKit

struct ContentView: View {
    @EnvironmentObject var vm: ServerViewModel
    @State private var showPasswordSheet = false
    @State private var newPassword = ""
    @State private var copiedText: String?

    var body: some View {
        ZStack {
            NavigationStack {
                ScrollView {
                    VStack(spacing: 16) {
                        statusCard
                        if !vm.isPasswordConfigured {
                            passwordWarningCard
                        }
                        connectionCard
                        storageCard
                        controlsCard
                        logCard
                    }
                    .padding(20)
                }
                .background(Color(.systemGroupedBackground))
                .navigationTitle("iPadNAS")
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button {
                            vm.isDimMode = true
                        } label: {
                            Label("대기 모드", systemImage: "moon.fill")
                        }
                    }
                }
            }

            if vm.isDimMode {
                standbyOverlay
            }
        }
        .sheet(isPresented: $showPasswordSheet) {
            passwordSheet
        }
    }

    // MARK: - Cards

    private var statusCard: some View {
        HStack(spacing: 16) {
            Circle()
                .fill(vm.isRunning ? Color.green : Color.red)
                .frame(width: 14, height: 14)

            VStack(alignment: .leading, spacing: 4) {
                Text(vm.isRunning ? "NAS 서버 실행 중" : "NAS 서버 중지됨")
                    .font(.headline)
                Text("활성 연결 \(vm.activeConnections) · 배터리 \(batteryText)")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }

            Spacer()

            Button(vm.isRunning ? "중지" : "시작") {
                vm.toggleServer()
            }
            .buttonStyle(.borderedProminent)
            .tint(vm.isRunning ? .red : .blue)
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(16)
    }

    private var passwordWarningCard: some View {
        HStack {
            Image(systemName: "lock.trianglebadge.exclamationmark.fill")
                .foregroundColor(.orange)
                .font(.title2)
            VStack(alignment: .leading, spacing: 2) {
                Text("관리자 비밀번호가 아직 설정되지 않았습니다")
                    .font(.subheadline.bold())
                Text("외부 및 브라우저 접속 전 반드시 비밀번호를 설정하세요.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button("설정") { showPasswordSheet = true }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
        }
        .padding()
        .background(Color.orange.opacity(0.12))
        .cornerRadius(16)
    }

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("접속 주소")
                .font(.headline)

            urlRow(title: "LAN 주소 (cloudflared 대상)", url: vm.localURLString)
            urlRow(title: "Bonjour 주소", url: vm.bonjourURLString)

            if let copied = copiedText {
                Text("복사됨: \(copied)")
                    .font(.caption)
                    .foregroundColor(.green)
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(16)
    }

    private func urlRow(title: String, url: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundColor(.secondary)
                Text(url).font(.system(.body, design: .monospaced))
            }
            Spacer()
            Button {
                UIPasteboard.general.string = url
                copiedText = url
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.bordered)
        }
    }

    private var storageCard: some View {
        let total = max(1, vm.stats.totalBytes)
        let ratio = Double(vm.stats.usedByDeviceBytes) / Double(total)

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("저장공간").font(.headline)
                Spacer()
                Text("여유 \(formatBytes(vm.stats.availableBytes))")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }

            ProgressView(value: min(1.0, max(0.0, ratio)))
                .tint(.blue)

            HStack {
                Text("NAS 사용: \(formatBytes(vm.stats.usedByNASBytes))")
                Spacer()
                Text("휴지통: \(formatBytes(vm.stats.usedByTrashBytes))")
                Spacer()
                Text("전체: \(formatBytes(vm.stats.totalBytes))")
            }
            .font(.caption)
            .foregroundColor(.secondary)
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(16)
    }

    private var controlsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("운용 설정").font(.headline)

            Toggle("화면 항상 켜기 (상시 NAS 운용)", isOn: $vm.keepScreenAwake)

            HStack {
                Button {
                    showPasswordSheet = true
                } label: {
                    Label(vm.isPasswordConfigured ? "비밀번호 변경" : "비밀번호 설정", systemImage: "key.fill")
                }
                .buttonStyle(.bordered)

                Button(role: .destructive) {
                    vm.revokeAllSessions()
                } label: {
                    Label("모든 기기 로그아웃", systemImage: "rectangle.portrait.and.arrow.right")
                }
                .buttonStyle(.bordered)

                Spacer()

                Button {
                    vm.refreshDeviceInfo()
                } label: {
                    Label("새로고침", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(16)
    }

    private var logCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("최근 로그").font(.headline)
            if vm.logs.isEmpty {
                Text("아직 로그가 없습니다.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                ForEach(vm.logs.prefix(15)) { entry in
                    HStack(alignment: .top, spacing: 8) {
                        Text(entry.timestamp, style: .time)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundColor(.secondary)
                        Text(entry.message)
                            .font(.system(.caption, design: .monospaced))
                        Spacer()
                    }
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(16)
    }

    // MARK: - Standby Dim Mode

    private var standbyOverlay: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 14) {
                Text(Date(), style: .time)
                    .font(.system(size: 64, weight: .ultraLight, design: .rounded))
                    .foregroundColor(.white.opacity(0.6))
                HStack(spacing: 8) {
                    Circle()
                        .fill(vm.isRunning ? Color.green.opacity(0.8) : Color.red.opacity(0.8))
                        .frame(width: 8, height: 8)
                    Text(vm.localURLString)
                        .font(.system(.subheadline, design: .monospaced))
                        .foregroundColor(.white.opacity(0.45))
                }
                Text("여유 \(formatBytes(vm.stats.availableBytes)) · 배터리 \(batteryText)")
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.35))
                Text("화면을 탭하면 대시보드로 돌아갑니다")
                    .font(.caption2)
                    .foregroundColor(.white.opacity(0.2))
                    .padding(.top, 20)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            vm.isDimMode = false
        }
    }

    // MARK: - Password Sheet

    private var passwordSheet: some View {
        NavigationStack {
            Form {
                Section(header: Text("관리자 비밀번호")) {
                    SecureField("최소 6자 이상 입력", text: $newPassword)
                }
                Section {
                    Button("저장") {
                        let trimmed = newPassword.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard trimmed.count >= 6 else { return }
                        vm.setAdminPassword(trimmed)
                        newPassword = ""
                        showPasswordSheet = false
                    }
                    .disabled(newPassword.trimmingCharacters(in: .whitespacesAndNewlines).count < 6)
                }
            }
            .navigationTitle("비밀번호 설정")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("취소") {
                        newPassword = ""
                        showPasswordSheet = false
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private var batteryText: String {
        guard vm.batteryLevel >= 0 else { return "확인 불가" }
        let pct = Int(round(vm.batteryLevel * 100))
        let state: String
        switch vm.batteryState {
        case .charging: state = "충전 중"
        case .full: state = "완충"
        case .unplugged: state = "배터리"
        default: state = ""
        }
        return state.isEmpty ? "\(pct)%" : "\(pct)% (\(state))"
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
