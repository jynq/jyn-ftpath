import Citadel

// Citadel never closes directory handles, so a channel is replaced before the server runs out of them.
actor DirectoryListingChannels {
    private static let maximumListingsPerChannel = 64

    private final class Channel {
        let client: SFTPClient
        var startedListings = 0
        var activeListings = 0

        init(client: SFTPClient) {
            self.client = client
        }
    }

    private let connection: SFTPConnection
    private var current: Channel?
    private var opening: Task<Void, Error>?

    init(connection: SFTPConnection) {
        self.connection = connection
    }

    func list(atPath path: String) async throws -> [SFTPPathComponent] {
        let channel = try await availableChannel()
        channel.startedListings += 1
        channel.activeListings += 1
        do {
            let names = try await channel.client.listDirectory(atPath: path)
            await release(channel)
            return names.flatMap(\.components)
        } catch {
            await release(channel)
            throw error
        }
    }

    func close() async {
        try? await current?.client.close()
        current = nil
    }

    private func availableChannel() async throws -> Channel {
        while true {
            if let current, current.startedListings < Self.maximumListingsPerChannel { return current }
            let task = opening ?? Task { try await openChannel() }
            opening = task
            try await task.value
        }
    }

    private func openChannel() async throws {
        defer { opening = nil }
        current = Channel(client: try await connection.openChannel())
    }

    private func release(_ channel: Channel) async {
        channel.activeListings -= 1
        if channel.activeListings == 0, channel !== current { try? await channel.client.close() }
    }
}
