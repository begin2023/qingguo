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
    private var syncing = false

    func start(library: Library) {
        self.library = library
        library.syncDidChange = { [weak self] in
            self?.schedulePush()
        }
        client.start()
        guard pollingTask == nil else { return }
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.syncNow()
                do { try await Task.sleep(for: .seconds(2)) }
                catch { return }
            }
        }
    }

    func stop() {
        pollingTask?.cancel()
        pollingTask = nil
        pushTask?.cancel()
        pushTask = nil
        library?.syncDidChange = nil
        client.stop()
    }

    func syncNow() async {
        guard !syncing, let library, client.state == .connected else { return }
        syncing = true
        defer { syncing = false }
        let result = await client.exchangeLibrary(library.syncSnapshot)
        if case let .success(remote) = result, !Task.isCancelled {
            library.applyRemoteSync(remote)
        }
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
