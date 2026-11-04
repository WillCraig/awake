#if os(macOS)
import AwakeApp
import AwakeCore
import AwakeDaemon
import SwiftUI

@main
struct AwakeMenuApp: App {
    @StateObject private var store = MenuStore()

    var body: some Scene {
        // No WindowGroup. Quitting this process does not release holds.
        MenuBarExtra {
            MenuBarView(store: store)
        } label: {
            Image(systemName: store.iconIsActive ? "cup.and.saucer.fill" : "cup.and.saucer")
                .symbolRenderingMode(.monochrome)
                .help(store.tooltip)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class MenuStore: ObservableObject {
    @Published private(set) var presentation = MenuPresentation(
        idleLine: MenuCopy.idle,
        rows: [],
        displayLine: nil,
        footer: nil,
        tooltip: nil,
        iconIsActive: false
    )
    @Published private(set) var message: String?
    @Published var reason = ""
    @Published var choice = MenuChoice.indefinite
    @Published var duration = "1h"
    @Published var until = "18:00"
    @Published var display = false

    var iconIsActive: Bool { presentation.iconIsActive }
    var tooltip: String { presentation.tooltip ?? MenuCopy.idle }

    private let socketPath: String

    init() {
        socketPath = resolveLocations(socketFlag: nil, environment: ProcessInfo.processInfo.environment).socketPath
        Task { @MainActor in
            while !Task.isCancelled {
                self.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        refresh()
    }

    func refresh() {
        let socketPath = socketPath
        Task {
            let fetched = await Task.detached {
                Result<StatusDocument, Error> {
                    let data = try awakeTransact(try encodeRequest(.status), socketPath: socketPath)
                    return try decodeStatus(data)
                }
            }.value
            switch fetched {
            case .success(let status):
                presentation = presentMenu(status, now: Date(), timeZone: .current)
                message = nil
            case .failure:
                presentation = MenuPresentation(
                    idleLine: MenuCopy.idle,
                    rows: [],
                    displayLine: nil,
                    footer: nil,
                    tooltip: nil,
                    iconIsActive: false
                )
                message = MenuCopy.daemonDown
            }
        }
    }

    func startHold() {
        let socketPath = socketPath
        let reason = reason
        let display = display
        let start: MenuStart
        switch choice {
        case .indefinite:
            start = .indefinite
        case .duration:
            start = .duration(duration)
        case .until:
            start = .until(until)
        }
        let owner = menuOwner()
        let now = Date()
        let zone = TimeZone.current
        Task {
            let result: Result<Void, Error> = await Task.detached {
                do {
                    let command = try makeMenuHold(
                        reason: reason,
                        start: start,
                        display: display,
                        owner: owner,
                        now: now,
                        timeZone: zone
                    )
                    _ = try awakeTransact(try encodeRequest(.create(command)), socketPath: socketPath)
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value
            if case .failure(let error) = result {
                message = error.localizedDescription
            }
            refresh()
        }
    }

    func turnAllOff() {
        release(.all)
    }

    func releaseOne(_ id: UUID) {
        release(.id(id))
    }

    private func release(_ selector: ReleaseSelector) {
        let socketPath = socketPath
        Task {
            let result: Result<Void, Error> = await Task.detached {
                do {
                    _ = try awakeTransact(try encodeRequest(.release(selector)), socketPath: socketPath)
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value
            if case .failure(let error) = result {
                message = error.localizedDescription
            }
            refresh()
        }
    }
}

enum MenuChoice: String, CaseIterable, Identifiable {
    case indefinite = "Until I turn it off"
    case duration = "For a duration"
    case until = "Until a time"

    var id: String { rawValue }
}

struct MenuBarView: View {
    @ObservedObject var store: MenuStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let idle = store.presentation.idleLine {
                Text(idle)
                    .font(.headline)
            }
            ForEach(store.presentation.rows, id: \.id) { row in
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title).font(.headline)
                    Text(row.reason)
                    Text(row.end).foregroundStyle(.secondary)
                    Button("Release") { store.releaseOne(row.id) }
                }
            }
            if let display = store.presentation.displayLine {
                Text(display).foregroundStyle(.secondary)
            }
            if let footer = store.presentation.footer {
                Text(footer).foregroundStyle(.secondary)
            }
            if let message = store.message {
                Text(message).foregroundStyle(.red)
            }
            Divider()
            TextField("Reason", text: $store.reason)
            Picker("End", selection: $store.choice) {
                ForEach(MenuChoice.allCases) { choice in
                    Text(choice.rawValue).tag(choice)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            if store.choice == .duration {
                TextField("Duration", text: $store.duration)
            }
            if store.choice == .until {
                TextField("Time", text: $store.until)
            }
            Toggle("Display", isOn: $store.display)
            Button("Start") { store.startHold() }
            Divider()
            Button(MenuCopy.turnAllOff) { store.turnAllOff() }
                .disabled(store.presentation.rows.isEmpty)
        }
        .padding(12)
        .frame(width: 280)
    }
}

func menuOwner() -> String {
    let name = NSUserName()
    if (try? validateOwner(name)) != nil {
        return name
    }
    return "menu"
}
#else
import Foundation

@main
struct AwakeMenuMain {
    static func main() {
        FileHandle.standardError.write(Data("Awake menu bar is macOS-only\n".utf8))
        exit(1)
    }
}
#endif
