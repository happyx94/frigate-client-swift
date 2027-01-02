import FrigateKit

// retainEvent, unretainEvent and EventsQuery.favorites are deprecated (removed in Frigate 0.19), but the tests
// still cover them for older servers. Calling them through these protocols keeps the build free of deprecation
// warnings, which CI treats as errors.
protocol RetainCalls: Sendable {
    func retainEvent(_ id: String) async throws
    func unretainEvent(_ id: String) async throws
}

extension FrigateClient: RetainCalls {}

protocol FavoritesFilter {
    var favorites: Bool? { get set }
}

extension FavoritesFilter {
    mutating func setFavorites(_ on: Bool?) { favorites = on }
}

extension EventsQuery: FavoritesFilter {}
