import Foundation

/// Force-directed layout (Fruchterman–Reingold): everything repels, edges pull, a little gravity keeps loose groups near.
/// Starts from a fixed spiral instead of random positions, so the same notes always give the same map.
enum GraphLayout {
    typealias Point = SIMD2<Double>

    /// The distance between neighbouring nodes; the unit positions are measured in.
    static let spacing = 60.0

    static func spiral(_ i: Int) -> Point {
        let r = spacing * 0.8 * Double(i + 1).squareRoot(), a = Double(i) * 2.399963229728653      // golden angle
        return Point(r * cos(a), r * sin(a))
    }

    /// `start` holds positions to begin from, by node id: a changed map then moves as little as it can.
    static func positions(for g: ConceptGraph, start: [Int: Point] = [:]) -> [Point] {
        let n = g.nodes.count
        guard n > 0 else { return [] }
        var at = g.nodes.enumerated().map { start[$1.id] ?? spiral($0) }
        // Put a newcomer beside a neighbour that already has a place.
        for e in g.edges {
            for (new, old) in [(e.a, e.b), (e.b, e.a)] where !start.isEmpty && start[g.nodes[new].id] == nil {
                if let p = start[g.nodes[old].id] { at[new] = p + spiral(new % 7) * 0.4 }
            }
        }
        let warm = g.nodes.filter { start[$0.id] != nil }.count * 2 > n
        let rounds = warm ? 120 : 400, k2 = spacing * spacing
        var heat = spacing * (warm ? 0.1 : 3)
        let cool = pow(0.5 / heat, 1 / Double(rounds))

        func forces() -> [Point] {
            var push = Array(repeating: Point.zero, count: n)
            for i in 0..<n {
                for j in (i + 1)..<max(n, i + 1) {
                    var d = at[i] - at[j]
                    var q = (d * d).sum()
                    if q < 0.01 { d = Point(0.1 * Double(j - i), 0.1); q = (d * d).sum() }      // on top of each other
                    let f = d * (k2 / q)
                    push[i] += f; push[j] -= f
                }
                push[i] -= at[i] * 0.6
            }
            for e in g.edges {
                let d = at[e.a] - at[e.b], len = (d * d).sum().squareRoot()
                let f = d * (len / spacing) * (0.4 + 0.6 * e.strength)
                push[e.a] -= f; push[e.b] += f
            }
            return push
        }
        func move(_ i: Int, _ by: Point, atMost limit: Double) -> Double {
            let len = (by * by).sum().squareRoot()
            if len > 0 { at[i] += by * (min(len, limit) / len) }
            return min(len, limit)
        }
        for _ in 0..<rounds {
            if Task.isCancelled { return at }
            let push = forces()
            for i in 0..<n { _ = move(i, push[i], atMost: heat) }
            heat *= cool
        }
        // Cooling can stop with the map still unwinding, and the next redraw would carry on from there and jump.
        // So keep going until the forces die out. Well-connected nodes are stiffer, so they take smaller steps.
        var degree = Array(repeating: 0.0, count: n)
        for e in g.edges { degree[e.a] += 1; degree[e.b] += 1 }
        for _ in 0..<1000 {
            if Task.isCancelled { return at }
            let push = forces()
            var largest = 0.0
            for i in 0..<n { largest = max(largest, move(i, push[i] * (0.1 / (1 + degree[i])), atMost: spacing / 10)) }
            if largest < 0.05 { break }
        }
        return at
    }
}
