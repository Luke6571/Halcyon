import Foundation
import LibraryKit

public struct AnalyzedAsset: Sendable, Hashable {
    public let info: AssetInfo
    public let dHash: UInt64
    public let featurePrint: FeaturePrint
    public var sha256: Data?

    public init(info: AssetInfo, dHash: UInt64, featurePrint: FeaturePrint, sha256: Data? = nil) {
        self.info = info
        self.dHash = dHash
        self.featurePrint = featurePrint
        self.sha256 = sha256
    }

    /// Direct similarity to `other`; nil when the feature prints are not comparable.
    public func similarity(to other: AnalyzedAsset) -> NearSimilarity? {
        guard featurePrint.elementCount == other.featurePrint.elementCount,
              featurePrint.data.count == other.featurePrint.data.count else { return nil }
        return NearSimilarity(distance: featurePrint.distance(to: other.featurePrint),
                              hamming: PerceptualHash.hamming(dHash, other.dHash))
    }
}

public enum DuplicateKind: Sendable { case exact, near }

public struct DuplicateGroup: Sendable, Hashable, Identifiable {
    public let id: UUID
    public let kind: DuplicateKind
    /// At least 2 members, ordered by creation date ascending (nil last), then id.
    public let members: [AssetInfo]

    public init(id: UUID = UUID(), kind: DuplicateKind, members: [AssetInfo]) {
        self.id = id
        self.kind = kind
        self.members = members
    }
}

public enum DuplicateGrouper {
    private struct SizeKey: Hashable { let width: Int; let height: Int; let fileSize: Int64; let hasAdjustments: Bool }

    /// Assets sharing (pixelWidth, pixelHeight, fileSize, hasAdjustments); only these need checksumming.
    public static func exactCandidates(_ assets: [AnalyzedAsset]) -> [[AnalyzedAsset]] {
        var buckets: [SizeKey: [AnalyzedAsset]] = [:]
        for asset in assets {
            guard let size = asset.info.fileSize else { continue }
            buckets[SizeKey(width: asset.info.pixelWidth, height: asset.info.pixelHeight, fileSize: size,
                            hasAdjustments: asset.info.hasAdjustments), default: []].append(asset)
        }
        return buckets.values.filter { $0.count >= 2 }
    }

    public static func group(_ assets: [AnalyzedAsset]) -> [DuplicateGroup] {
        var groups: [DuplicateGroup] = []

        // 1. Exact groups by equal non-nil checksum.
        var bySha: [Data: [AnalyzedAsset]] = [:]
        for asset in assets {
            if let sha = asset.sha256 { bySha[sha, default: []].append(asset) }
        }
        var grouped = Set<String>()
        for members in bySha.values where members.count >= 2 {
            groups.append(DuplicateGroup(kind: .exact, members: sortedInfos(members)))
            for m in members { grouped.insert(m.info.id) }
        }

        // 2. Near groups among the rest. Sorting by popcount lets us stop the inner scan once
        // the popcount gap exceeds the prefilter (|pop(a)-pop(b)| <= hamming(a,b)).
        let rest = assets.filter { !grouped.contains($0.info.id) }
            .sorted { ($0.dHash.nonzeroBitCount, $0.info.id) < ($1.dHash.nonzeroBitCount, $1.info.id) }
        var uf = UnionFind(count: rest.count)
        for i in rest.indices {
            let pi = rest[i].dHash.nonzeroBitCount
            var j = i + 1
            while j < rest.count {
                if rest[j].dHash.nonzeroBitCount - pi > Thresholds.dHashPrefilter { break }
                if PerceptualHash.hamming(rest[i].dHash, rest[j].dHash) <= Thresholds.dHashPrefilter,
                   rest[i].featurePrint.elementCount == rest[j].featurePrint.elementCount,
                   rest[i].featurePrint.distance(to: rest[j].featurePrint) <= Thresholds.nearDuplicateDistance {
                    uf.union(i, j)
                }
                j += 1
            }
        }
        var clusters: [Int: [AnalyzedAsset]] = [:]
        for i in rest.indices { clusters[uf.find(i), default: []].append(rest[i]) }
        for members in clusters.values where members.count >= 2 {
            groups.append(DuplicateGroup(kind: .near, members: sortedInfos(members)))
        }

        return groups.sorted { lhs, rhs in
            infoOrder(lhs.members[0], rhs.members[0])
        }
    }

    private static func sortedInfos(_ assets: [AnalyzedAsset]) -> [AssetInfo] {
        assets.map(\.info).sorted(by: infoOrder)
    }

    private static func infoOrder(_ a: AssetInfo, _ b: AssetInfo) -> Bool {
        switch (a.creationDate, b.creationDate) {
        case let (x?, y?) where x != y: return x < y
        case (nil, .some): return false
        case (.some, nil): return true
        default: return a.id < b.id
        }
    }
}
