/// Something that takes time to work out, kept until what it was worked out from is different.
///
/// For what a page needs each time it is drawn. Comparing is cheap even for the longest
/// transcript, because two arrays that are still the same one are equal without a look inside.
public final class Remembered<Key: Equatable, Value> {
    private var last: (key: Key, value: Value)?

    public init() {}

    public func callAsFunction(_ key: Key, _ make: (Key) -> Value) -> Value {
        if let last, last.key == key { return last.value }
        let value = make(key)
        last = (key, value)
        return value
    }
}
