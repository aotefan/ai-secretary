struct SnapshotGate {
    private var generation = 0
    mutating func advance() -> Int { generation += 1; return generation }
    func accepts(_ candidate: Int) -> Bool { candidate == generation }
}
