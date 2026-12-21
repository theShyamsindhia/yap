import Foundation

/// A small cache that holds no more than `capacity` values and, when it is full, lets go
/// of the one asked for longest ago.
///
/// The cache's ordinary work takes the same time however many values are held, which is
/// O(1): asking for a value (`value(forKey:)`), keeping one (`insert(_:forKey:)`), moving
/// the value that was asked for to the newest place, and letting go of the oldest to make
/// room. Each is one dictionary lookup and a few integers written. Nothing is searched
/// and nothing is shifted. The keyboard asks its caches for something on every key it
/// draws, so a hit must not cost more as the cache fills.
///
/// `removeAll()` is not one of these. It is an eager purge that releases every stored
/// value and the memory they were kept in at once, so it is O(n) in the values held. It
/// is for letting everything go, as on a memory warning, not for the drawing path.
///
/// The order is a doubly linked list threaded through one array: each node names the
/// node asked for just before it and just after it by its place in the array. The array
/// never grows past `capacity`, since a new value in a full cache is written over the
/// node it evicts.
///
/// It is a value with no lock of its own. Keep it where one thread at a time reaches it.
public struct YapRecencyCache<Key: Hashable, Value> {
    private struct Node {
        var key: Key
        var value: Value
        /// The node asked for more recently than this one, or `none` for the newest.
        var newer: Int
        /// The node asked for longer ago than this one, or `none` for the oldest.
        var older: Int
    }

    private static var none: Int { -1 }

    /// The most values held at once. At least one.
    public let capacity: Int

    private var nodes: [Node] = []
    private var places: [Key: Int] = [:]
    private var newest = -1
    private var oldest = -1

    public init(capacity: Int) {
        self.capacity = max(capacity, 1)
        nodes.reserveCapacity(self.capacity)
        places.reserveCapacity(self.capacity)
    }

    public var count: Int { nodes.count }

    public var isEmpty: Bool { nodes.isEmpty }

    /// The value kept for `key`, which is now the last that will be let go.
    public mutating func value(forKey key: Key) -> Value? {
        guard let place = places[key] else { return nil }
        makeNewest(place)
        return nodes[place].value
    }

    /// Whether a value is kept for `key`. Asking does not change what is let go next.
    public func contains(_ key: Key) -> Bool {
        places[key] != nil
    }

    /// Keeps `value` for `key` as the last that will be let go.
    ///
    /// - Returns: the key whose value was let go to make room, if the cache was full and
    ///   `key` was not already in it.
    @discardableResult
    public mutating func insert(_ value: Value, forKey key: Key) -> Key? {
        if let place = places[key] {
            nodes[place].value = value
            makeNewest(place)
            return nil
        }
        guard nodes.count >= capacity else {
            let place = nodes.count
            nodes.append(Node(key: key, value: value, newer: Self.none, older: Self.none))
            places[key] = place
            linkAsNewest(place)
            return nil
        }
        // Full: the oldest node's place in the array is the new value's.
        let place = oldest
        let evicted = nodes[place].key
        unlink(place)
        places.removeValue(forKey: evicted)
        nodes[place].key = key
        nodes[place].value = value
        places[key] = place
        linkAsNewest(place)
        return evicted
    }

    /// Lets go of everything, and of the memory it was kept in.
    public mutating func removeAll() {
        nodes.removeAll(keepingCapacity: false)
        places.removeAll(keepingCapacity: false)
        newest = Self.none
        oldest = Self.none
    }

    /// Every key held, the one asked for longest ago first: the order they would be let
    /// go in. This walks the whole cache, and is for tests and diagnostics.
    public var keysOldestFirst: [Key] {
        var keys: [Key] = []
        keys.reserveCapacity(nodes.count)
        var place = oldest
        while place != Self.none {
            keys.append(nodes[place].key)
            place = nodes[place].newer
        }
        return keys
    }

    // MARK: The list

    private mutating func makeNewest(_ place: Int) {
        guard place != newest else { return }
        unlink(place)
        linkAsNewest(place)
    }

    private mutating func unlink(_ place: Int) {
        let newer = nodes[place].newer
        let older = nodes[place].older
        if newer == Self.none { newest = older } else { nodes[newer].older = older }
        if older == Self.none { oldest = newer } else { nodes[older].newer = newer }
        nodes[place].newer = Self.none
        nodes[place].older = Self.none
    }

    private mutating func linkAsNewest(_ place: Int) {
        nodes[place].newer = Self.none
        nodes[place].older = newest
        if newest != Self.none { nodes[newest].newer = place }
        newest = place
        if oldest == Self.none { oldest = place }
    }
}

extension YapRecencyCache: Sendable where Key: Sendable, Value: Sendable {}
