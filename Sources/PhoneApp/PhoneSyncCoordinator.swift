import Foundation
import Observation

/// Keeps the Mac connection alive while the phone app is open and exchanges
/// the personal library snapshot with it. Changes are pushed immediately;
/// a light poll pulls changes made on the Mac while the phone is idle.
@MainActor
@Observable
final class PhoneSyncCoordinator {
    let client = LANPhoneClient()

    private weak var library: Library?
    private var pollingTask: Task<Void, Never>?
    private var pushTask: Task<Void, Never>?
    private var exchange: Task<Void, Never>?
    private var foreground = true

    func start(library: Library) {
        self.library = library
        library.syncDidChange = { [weak self] in
            self?.schedulePush()
        }
        client.start()
        guard pollingTask == nil else { return }
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                if let self, self.foreground {
                    self.client.reconnectIfNeeded()
                    await self.syncNow()
                }
                do { try await Task.sleep(for: .seconds(2)) }
                catch { return }
            }
        }
    }

    func suspend() {
        foreground = false
        Task { await syncNow() }
    }

    func resume() {
        foreground = true
        client.start()
        client.reconnectIfNeeded(immediately: true)
        Task { await syncNow() }
    }

    func syncNow() async {
        if let exchange {
            await exchange.value
            return
        }
        guard let library, client.state == .connected else { return }
        let work = Task { [client] in
            let result = await client.exchangeLibrary(library.syncSnapshot)
            if case let .success(remote) = result, remote != library.syncSnapshot {
                library.applyRemoteSync(remote)
            }
        }
        exchange = work
        await work.value
        exchange = nil
    }

    private func schedulePush() {
        pushTask?.cancel()
        pushTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(180)) }
            catch { return }
            await self?.syncNow()
        }
    }
}
