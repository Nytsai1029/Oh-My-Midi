import Foundation

/// Splits `count` items into runs that are worked on at the same time. Small jobs stay on the calling thread.
public func inParallel(_ count: Int, run: Int = 16_384, _ work: (Range<Int>) -> Void) {
    let runs = (count + run - 1) / run
    guard runs > 1 else { return work(0..<count) }
    DispatchQueue.concurrentPerform(iterations: runs) { work($0 * run..<min(count, ($0 + 1) * run)) }
}

extension Array {
    /// `map` in parallel, for work that does not depend on the other elements.
    func parallelMap<T>(_ transform: (Element) -> T) -> [T] {
        withUnsafeBufferPointer { from in
            [T](unsafeUninitializedCapacity: count) { to, filled in
                let base = to.baseAddress
                inParallel(count) { for index in $0 { (base! + index).initialize(to: transform(from[index])) } }
                filled = count
            }
        }
    }
}

/// Positions of the items sorted by `start`, then by `rank`, then by where they were. A radix sort, since files can hold a million notes.
func order(_ count: Int, start: (Int) -> Double, rank: (Int) -> UInt8) -> [Int32] {
    struct Item { var key: UInt64; var index: Int32 }
    var items = (0..<count).map { index -> Item in
        // Turns the order of doubles into the order of whole numbers. Adding zero makes both zeros the same.
        let bits = (start(index) + 0).bitPattern
        return Item(key: bits >> 63 == 1 ? ~bits : bits | 1 << 63, index: Int32(index))
    }
    var spare = items
    func pass(_ digit: (Item) -> Int) {
        var places = [Int](repeating: 0, count: 2048)
        for item in items { places[digit(item)] += 1 }
        // Nothing would move if every item shares the digit.
        if places.contains(count) { return }
        var next = 0
        for index in places.indices { (places[index], next) = (next, next + places[index]) }
        for item in items {
            let digit = digit(item)
            spare[places[digit]] = item
            places[digit] += 1
        }
        swap(&items, &spare)
    }
    pass { Int(rank(Int($0.index))) }
    for shift in stride(from: UInt64(0), to: 64, by: 11) { pass { Int($0.key >> shift & 2047) } }
    return items.map(\.index)
}
