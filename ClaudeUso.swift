// ClaudeUso — app de barra de menús para macOS
// Muestra en dos gráficas circulares el % usado de tu plan de Claude:
//   • Sesión (ventana móvil de 5 horas)
//   • Semanal (ventana móvil de 7 días)
// Se actualiza cada 60 s, al abrir el panel y al despertar el Mac,
// y se abre sola al iniciar sesión (activable desde el panel).
//
// Fuente de datos: el mismo endpoint que usa Claude Code para /usage
// (https://api.anthropic.com/api/oauth/usage). No es una API pública
// documentada, así que podría cambiar sin aviso.
// El token se lee del Llavero de macOS (lo guarda Claude Code al iniciar
// sesión) y solo se usa para esa llamada; nunca se escribe en disco.

import SwiftUI
import AppKit
import Foundation
import ServiceManagement

// MARK: - Modelo de la respuesta

struct UsageWindow: Decodable {
    let utilization: Double?
    let resets_at: String?
}

struct UsageResponse: Decodable {
    let five_hour: UsageWindow?
    let seven_day: UsageWindow?
}

enum UsageError: LocalizedError {
    case noCredentials
    case expired
    case http(Int)
    case rateLimited
    case other(String)

    var errorDescription: String? {
        switch self {
        case .noCredentials:
            return "No encuentro tu sesión de Claude Code. Instálalo y ejecuta `claude` en la Terminal para iniciar sesión con tu cuenta del plan."
        case .expired:
            return "La sesión ha caducado. Abre Claude Code un momento (ejecuta `claude`) para que renueve el acceso y pulsa actualizar."
        case .rateLimited:
            return "Demasiadas consultas seguidas; reintento en un momento."
        case .http(let code):
            return "El servidor respondió con el error \(code). Inténtalo más tarde."
        case .other(let msg):
            return msg
        }
    }
}

// MARK: - Lógica

@MainActor
final class UsageModel: ObservableObject {
    @Published var session: Double?
    @Published var weekly: Double?
    @Published var sessionReset: Date?
    @Published var weeklyReset: Date?
    @Published var error: String?
    @Published var lastUpdate: Date?
    @Published var loading = false
    @Published var launchAtLogin = false
    @Published var loginError: String?

    /// Cada cuánto se consulta el uso (segundos)
    static let interval: TimeInterval = 60

    private var timer: Timer?
    private var backoffUntil: Date?

    init() {
        setupLaunchAtLogin()
        Task { await refresh() }
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        // Al despertar el Mac, actualiza enseguida
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 3_000_000_000) // deja que vuelva la red
                await self?.refresh(force: true)
            }
        }
    }

    // MARK: Inicio de sesión

    private func setupLaunchAtLogin() {
        let key = "launchAtLoginConfigured"
        if !UserDefaults.standard.bool(forKey: key) {
            // Primera vez: se activa por defecto
            setLaunchAtLogin(true)
            UserDefaults.standard.set(true, forKey: key)
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = "No he podido \(on ? "activar" : "desactivar") el inicio automático. Mueve la app a /Aplicaciones y vuelve a intentarlo."
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
        if SMAppService.mainApp.status == .requiresApproval {
            loginError = "Apruébalo en Ajustes del Sistema → General → Ítems de inicio."
        }
    }

    var menuTitle: String {
        func fmt(_ v: Double?) -> String { v.map { "\(Int($0.rounded()))%" } ?? "–" }
        return "✳︎ \(fmt(session)) · \(fmt(weekly))"
    }

    func refresh(force: Bool = false) async {
        if loading { return }
        if !force, let until = backoffUntil, until > Date() { return }
        loading = true
        defer { loading = false }
        do {
            let token = try await Task.detached { try UsageModel.readToken() }.value
            let usage = try await UsageModel.fetchUsage(token: token)
            session = usage.five_hour?.utilization ?? 0
            weekly = usage.seven_day?.utilization ?? 0
            sessionReset = UsageModel.parseDate(usage.five_hour?.resets_at)
            weeklyReset = UsageModel.parseDate(usage.seven_day?.resets_at)
            error = nil
            backoffUntil = nil
            lastUpdate = Date()
        } catch UsageError.rateLimited {
            backoffUntil = Date().addingTimeInterval(180)
            if lastUpdate == nil { self.error = UsageError.rateLimited.localizedDescription }
        } catch {
            self.error = error.localizedDescription
        }
    }

    // Lee el token OAuth que guarda Claude Code.
    // 1) Llavero de macOS (servicio "Claude Code-credentials")
    // 2) Archivo ~/.claude/.credentials.json (algunas instalaciones)
    nonisolated static func readToken() throws -> String {
        var raw: Data?

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do {
            try p.run()
            p.waitUntilExit()
            if p.terminationStatus == 0 {
                raw = out.fileHandleForReading.readDataToEndOfFile()
            }
        } catch { /* sigue con el archivo */ }

        if raw == nil || raw?.isEmpty == true {
            let file = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".claude/.credentials.json")
            raw = try? Data(contentsOf: file)
        }

        guard let data = raw,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = json["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty
        else { throw UsageError.noCredentials }

        if let expiresAt = oauth["expiresAt"] as? Double,
           Date(timeIntervalSince1970: expiresAt / 1000) < Date() {
            throw UsageError.expired
        }
        return token
    }

    nonisolated static func fetchUsage(token: String) async throws -> UsageResponse {
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        req.httpMethod = "GET"
        req.timeoutInterval = 15
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("ClaudeUso-macOS/1.0", forHTTPHeaderField: "User-Agent")

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw UsageError.other("Respuesta no válida.") }
        if http.statusCode == 401 || http.statusCode == 403 { throw UsageError.expired }
        if http.statusCode == 429 { throw UsageError.rateLimited }
        guard (200..<300).contains(http.statusCode) else { throw UsageError.http(http.statusCode) }
        do {
            return try JSONDecoder().decode(UsageResponse.self, from: data)
        } catch {
            throw UsageError.other("No he podido leer la respuesta (puede que el formato haya cambiado).")
        }
    }

    nonisolated static func parseDate(_ s: String?) -> Date? {
        guard let s else { return nil }
        // Quita fracciones de segundo (p. ej. .123456) que ISO8601DateFormatter no siempre acepta
        let clean = s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: clean)
    }
}

// MARK: - Vistas

struct Donut: View {
    let title: String
    let percent: Double?
    let reset: Date?

    private var fraction: CGFloat { CGFloat(min(max((percent ?? 0) / 100, 0), 1)) }

    private var color: Color {
        guard let p = percent else { return .gray }
        if p >= 80 { return .red }
        if p >= 50 { return .orange }
        return .green
    }

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle()
                    .stroke(Color.secondary.opacity(0.18), lineWidth: 14)
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(color, style: StrokeStyle(lineWidth: 14, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.6), value: fraction)
                VStack(spacing: 0) {
                    Text(percent.map { "\(Int($0.rounded()))%" } ?? "–")
                        .font(.system(size: 24, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text("usado")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 112, height: 112)

            Text(title).font(.headline)

            TimelineView(.periodic(from: .now, by: 30)) { ctx in
                Text(resetText(now: ctx.date))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
    }

    private func resetText(now: Date) -> String {
        guard let reset else { return " " }
        let abs = DateFormatter()
        abs.locale = Locale(identifier: "es_ES")
        abs.dateFormat = Calendar.current.isDate(reset, inSameDayAs: now) ? "HH:mm" : "EEE HH:mm"

        let rel = DateComponentsFormatter()
        rel.unitsStyle = .abbreviated
        rel.maximumUnitCount = 2
        rel.allowedUnits = [.day, .hour, .minute]
        var cal = Calendar.current
        cal.locale = Locale(identifier: "es_ES")
        rel.calendar = cal

        let interval = max(reset.timeIntervalSince(now), 0)
        let relStr = rel.string(from: interval) ?? ""
        return "Reinicio: \(abs.string(from: reset))\n(en \(relStr))"
    }
}

struct ContentView: View {
    @ObservedObject var model: UsageModel

    var body: some View {
        VStack(spacing: 16) {
            Text("Uso de tu plan de Claude")
                .font(.title3.bold())

            HStack(alignment: .top, spacing: 28) {
                Donut(title: "Sesión (5 h)", percent: model.session, reset: model.sessionReset)
                Donut(title: "Semanal", percent: model.weekly, reset: model.weeklyReset)
            }

            if let e = model.error {
                Text(e)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            Toggle("Abrir al iniciar sesión", isOn: Binding(
                get: { model.launchAtLogin },
                set: { model.setLaunchAtLogin($0) }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .frame(maxWidth: .infinity, alignment: .leading)

            if let e = model.loginError {
                Text(e).font(.caption).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if let d = model.lastUpdate {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        let secs = max(Int(ctx.date.timeIntervalSince(d)), 0)
                        Text(secs < 60 ? "Actualizado hace \(secs) s" : "Actualizado hace \(secs / 60) min")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                if model.loading { ProgressView().controlSize(.small) }
                Spacer()
                Button {
                    Task { await model.refresh(force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(model.loading)
                .help("Actualizar ahora")

                Button("Salir") { NSApp.terminate(nil) }
            }
        }
        .padding(18)
        .frame(width: 330)
        .onAppear { Task { await model.refresh() } } // al abrir el panel
    }
}

@main
struct ClaudeUsoApp: App {
    @StateObject private var model = UsageModel()

    var body: some Scene {
        MenuBarExtra {
            ContentView(model: model)
        } label: {
            Text(model.menuTitle)
        }
        .menuBarExtraStyle(.window)
    }
}
