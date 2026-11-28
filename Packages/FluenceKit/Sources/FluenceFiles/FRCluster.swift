import Foundation

/// Groups similar things from their number vectors. Average linkage with a distance cut-off: two groups merge only
/// while their members are, on average, closer than `threshold`. Pure and deterministic.
public enum FRCluster {
    public static func cosineDistance(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 2 }
        var dot = 0.0, na = 0.0, nb = 0.0
        for i in a.indices { dot += Double(a[i]) * Double(b[i]); na += Double(a[i]) * Double(a[i]); nb += Double(b[i]) * Double(b[i]) }
        guard na > 0, nb > 0 else { return 2 }
        return max(0, 1 - dot / (na.squareRoot() * nb.squareRoot()))
    }

    /// Indexes of the vectors in each group of at least `minSize`, biggest group first.
    public static func groups(_ vectors: [[Float]], threshold: Double, minSize: Int = 3) -> [[Int]] {
        let n = min(vectors.count, 600)
        guard n >= minSize else { return [] }
        var d = [[Double]](repeating: [Double](repeating: 0, count: n), count: n)
        for i in 0..<n { for j in (i + 1)..<max(i + 1, n) { d[i][j] = cosineDistance(vectors[i], vectors[j]); d[j][i] = d[i][j] } }
        var members: [[Int]?] = (0..<n).map { [$0] }
        while true {
            var best = (distance: threshold, a: -1, b: -1)
            for i in 0..<n where members[i] != nil {
                for j in (i + 1)..<max(i + 1, n) where members[j] != nil && d[i][j] < best.distance { best = (d[i][j], i, j) }
            }
            guard best.a >= 0, let a = members[best.a], let b = members[best.b] else { break }
            let wa = Double(a.count), wb = Double(b.count)
            for k in 0..<n where k != best.a && k != best.b && members[k] != nil {
                let merged = (d[best.a][k] * wa + d[best.b][k] * wb) / (wa + wb)
                d[best.a][k] = merged; d[k][best.a] = merged
            }
            members[best.a] = a + b
            members[best.b] = nil
        }
        return members.compactMap { $0 }.filter { $0.count >= minSize }.map { $0.sorted() }.sorted { $0.count != $1.count ? $0.count > $1.count : $0[0] < $1[0] }
    }
}
