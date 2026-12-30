import AppKit
import ServiceManagement
import SwiftUI

struct Listener: Identifiable {
    let pid: Int32
    let command: String
    let bind: String
    let port: Int?
    let cwd: String
    let arguments: String
    let started: String
    var id: String { "\(pid):\(bind)" }
    var project: String { cwd == "unknown" ? command : URL(fileURLWithPath: cwd).lastPathComponent }
    var address: String? { port.map { "http://localhost:\($0)" } }
}

enum DiscoveryError: LocalizedError {
    case failed(String)
    var errorDescription: String? {
        if case let .failed(message) = self { return message }
        return nil
    }
}

func command(_ executable: String, _ arguments: [String]) throws -> String {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw DiscoveryError.failed("\(URL(fileURLWithPath: executable).lastPathComponent) exited with status \(process.terminationStatus).")
    }
    return String(decoding: data, as: UTF8.self)
}

func processInfo(_ pid: Int32, field: String) -> String {
    (try? command("/bin/ps", ["-p", String(pid), "-o", "\(field)="]).trimmingCharacters(in: .whitespacesAndNewlines)) ?? ""
}

func discoverListeners() throws -> [Listener] {
    let output = try command("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-Fpcn"])
    var pid: Int32?
    var name = ""
    var rows: [(Int32, String, String)] = []
    for line in output.split(separator: "\n") {
        guard let tag = line.first else { continue }
        let value = String(line.dropFirst())
        switch tag {
        case "p": pid = Int32(value); name = ""
        case "c": name = value
        case "n": if let pid { rows.append((pid, name, value)) }
        default: break
        }
    }
    var metadata: [Int32: (String, String, String)] = [:]
    var seen = Set<String>()
    var listeners: [Listener] = []
    for (pid, name, bind) in rows {
        guard seen.insert("\(pid):\(bind)").inserted else { continue }
        if metadata[pid] == nil {
            let cwdOutput = (try? command("/usr/sbin/lsof", ["-a", "-p", String(pid), "-d", "cwd", "-Fn"])) ?? ""
            let cwd = cwdOutput.split(separator: "\n").first(where: { $0.first == "n" }).map { String($0.dropFirst()) } ?? "unknown"
            metadata[pid] = (cwd, processInfo(pid, field: "args"), processInfo(pid, field: "lstart"))
        }
        let info = metadata[pid]!
        let port = bind.split(separator: ":").last.flatMap { Int($0) }
        listeners.append(Listener(pid: pid, command: name.isEmpty ? "unknown" : name, bind: bind, port: port, cwd: info.0, arguments: info.1, started: info.2))
    }
    return listeners.sorted { ($0.port ?? Int.max, $0.pid, $0.bind) < ($1.port ?? Int.max, $1.pid, $1.bind) }
}

final class ServiceModel: ObservableObject {
    @Published var listeners: [Listener] = []
    @Published var search = ""
    @Published var refreshing = false
    @Published var message: String?
    @Published var lastChecked: Date?
    @Published var stopping: Set<Int32> = []
    @Published var loginStatus = SMAppService.mainApp.status

    var filtered: [Listener] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return listeners }
        return listeners.filter { "\($0.pid) \($0.port.map(String.init) ?? "") \($0.command) \($0.bind) \($0.cwd) \($0.arguments)".localizedCaseInsensitiveContains(query) }
    }

    func refresh() {
        guard !refreshing else { return }
        refreshing = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try discoverListeners() }
            DispatchQueue.main.async {
                self.refreshing = false
                switch result {
                case .success(let listeners):
                    withAnimation(.easeInOut(duration: 0.2)) { self.listeners = listeners }
                    self.lastChecked = Date()
                case .failure(let error): self.message = "Could not refresh services: \(error.localizedDescription)"
                }
            }
        }
    }

    func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { message = "Could not change launch at login: \(error.localizedDescription)" }
        loginStatus = SMAppService.mainApp.status
        if loginStatus == .requiresApproval { message = "Approve Localhost in System Settings > General > Login Items to launch at login." }
    }

    func stop(_ listener: Listener, force: Bool) {
        let alert = NSAlert()
        alert.messageText = force ? "Force stop this process?" : "Stop this process?"
        alert.informativeText = "\(listener.project) (PID \(listener.pid)) will stop, including any other ports it owns.\(force ? " Unsaved work may be lost." : "")"
        alert.addButton(withTitle: force ? "Force Stop" : "Stop")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        stopping.insert(listener.pid)
        DispatchQueue.global(qos: .userInitiated).async {
            let started = processInfo(listener.pid, field: "lstart")
            let stillListening = (try? discoverListeners().contains { $0.pid == listener.pid && $0.bind == listener.bind }) ?? false
            let result: String?
            if listener.started.isEmpty || started != listener.started || !stillListening {
                result = "The process changed or is no longer listening. Refresh and try again."
            } else if kill(listener.pid, force ? SIGKILL : SIGTERM) != 0 {
                result = "Could not stop PID \(listener.pid): \(String(cString: strerror(errno)))"
            } else {
                Thread.sleep(forTimeInterval: 2)
                let currentStart = processInfo(listener.pid, field: "lstart")
                result = currentStart == listener.started
                    ? (force ? "PID \(listener.pid) is still running after force stop." : "PID \(listener.pid) is still running. You can try Force stop in Details.")
                    : "\(listener.project) stopped."
            }
            DispatchQueue.main.async {
                self.stopping.remove(listener.pid)
                self.message = result
                self.refresh()
            }
        }
    }
}

struct MenuView: View {
    @ObservedObject var model: ServiceModel
    @State private var expanded: String?
    private let timer = Timer.publish(every: 10, on: .main, in: .common).autoconnect()
    private let accent = Color(red: 0.55, green: 0.87, blue: 0.65)
    private let muted = Color(red: 0.61, green: 0.64, blue: 0.61)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                Image(systemName: "terminal.fill")
                    .font(.system(size: 17, weight: .semibold)).foregroundStyle(accent)
                    .frame(width: 38, height: 38).background(accent.opacity(0.12)).cornerRadius(10)
                VStack(alignment: .leading, spacing: 3) {
                    Text("LOCALHOST").font(.system(size: 11, weight: .bold, design: .monospaced)).tracking(1.4)
                    Text("SERVICE CONTROL").font(.system(size: 9, weight: .medium, design: .monospaced)).tracking(1).foregroundStyle(muted)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text("\(model.listeners.count) LISTENING").font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(accent)
                    HStack(spacing: 5) {
                        if let date = model.lastChecked { Text("Checked \(date.formatted(date: .omitted, time: .shortened))") }
                        Button(action: model.refresh) { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.plain).help("Refresh services").disabled(model.refreshing)
                    }.font(.system(size: 10)).foregroundStyle(muted)
                }
            }.padding(16)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(muted)
                TextField("Search port, project, or process", text: $model.search).textFieldStyle(.plain)
                if !model.search.isEmpty {
                    Button(action: { model.search = "" }) { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(muted).help("Clear search")
                }
            }.font(.system(size: 12)).padding(10)
                .background(Color.white.opacity(0.06)).cornerRadius(8).padding(.horizontal, 16).padding(.bottom, 12)
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            ScrollView {
                LazyVStack(spacing: 0) {
                    if model.filtered.isEmpty {
                        Text(model.refreshing ? "Looking for services..." : "No matching services")
                            .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(24)
                    }
                    ForEach(model.filtered) { listener in
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(spacing: 10) {
                                Circle().fill(accent).frame(width: 6, height: 6)
                                Text(listener.port.map { ":\($0)" } ?? listener.bind)
                                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                                    .foregroundStyle(accent).frame(width: 62, alignment: .leading).lineLimit(1)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(listener.project).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                                    Text("\(listener.command)  ·  PID \(listener.pid)").font(.system(size: 10, design: .monospaced)).foregroundStyle(muted).lineLimit(1)
                                }
                                Spacer()
                                if let address = listener.address, let url = URL(string: address) {
                                    Button(action: { NSWorkspace.shared.open(url) }) { Image(systemName: "arrow.up.right.square") }.help("Open localhost address")
                                    Button(action: { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(address, forType: .string) }) { Image(systemName: "doc.on.doc") }.help("Copy localhost address")
                                }
                                Button(action: { expanded = expanded == listener.id ? nil : listener.id }) { Image(systemName: expanded == listener.id ? "chevron.up" : "chevron.down") }.help("Toggle details")
                                Button(action: { model.stop(listener, force: false) }) {
                                    if model.stopping.contains(listener.pid) { ProgressView().controlSize(.small) }
                                    else { Text("STOP").font(.system(size: 9, weight: .bold, design: .monospaced)).tracking(0.5) }
                                }.disabled(model.stopping.contains(listener.pid)).help("Stop process")
                            }
                            .buttonStyle(.borderless)
                            if expanded == listener.id {
                                Text(listener.bind).font(.caption).foregroundStyle(muted).textSelection(.enabled)
                                Text(listener.cwd).font(.caption).foregroundStyle(muted).textSelection(.enabled)
                                if !listener.arguments.isEmpty { Text(listener.arguments).font(.caption).foregroundStyle(muted).textSelection(.enabled) }
                                HStack {
                                    Spacer()
                                    Button("Force stop") { model.stop(listener, force: true) }.disabled(model.stopping.contains(listener.pid))
                                }.controlSize(.small)
                            }
                        }.padding(.horizontal, 16).padding(.vertical, 10)
                        Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1)
                    }
                }
            }.frame(height: 310)
            if let message = model.message {
                HStack(alignment: .top) {
                    Text(message).font(.caption).textSelection(.enabled)
                    Spacer()
                    Button(action: { model.message = nil }) { Image(systemName: "xmark") }.buttonStyle(.borderless)
                }.padding(10)
                Divider()
            }
            HStack {
                Toggle("Launch at login", isOn: Binding(get: { model.loginStatus == .enabled }, set: model.setLogin))
                    .toggleStyle(.checkbox)
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }.padding(12)
        }
        .frame(width: 440)
        .background(Color(red: 0.095, green: 0.11, blue: 0.105))
        .preferredColorScheme(.dark)
        .onAppear { model.loginStatus = SMAppService.mainApp.status; model.refresh() }
        .onReceive(timer) { _ in model.refresh() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private let model = ServiceModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "terminal", accessibilityDescription: "Localhost services")
        statusItem.button?.action = #selector(togglePopover)
        statusItem.button?.target = self
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: MenuView(model: model))
    }

    @objc private func togglePopover() {
        if popover.isShown { popover.performClose(nil) }
        else if let button = statusItem.button { popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY) }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
