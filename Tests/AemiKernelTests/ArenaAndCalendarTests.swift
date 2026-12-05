import AemiKernel
import Testing

@Suite
struct ArenaAndCalendarTests {
    @Test func `CivilCalendar round-trips epoch, leap years, and negative dates`() {
        #expect(CivilCalendar.days(year: 1970, month: 1, day: 1) == 0)
        #expect(CivilCalendar.date(days: 0) == (1970, 1, 1))
        #expect(CivilCalendar.days(year: 2000, month: 2, day: 29) == 11_016)
        #expect(CivilCalendar.date(days: 11_016) == (2000, 2, 29))
        #expect(CivilCalendar.days(year: 1969, month: 12, day: 31) == -1)
        #expect(CivilCalendar.date(days: -1) == (1969, 12, 31))
        #expect(CivilCalendar.days(year: 1, month: 1, day: 1) == -719_162)
        #expect(CivilCalendar.date(days: -719_162) == (1, 1, 1))
    }

    @Test func `Arena grows, mutates, truncates, and reads back in order`() {
        var arena = Arena<UInt32>(capacity: 2)
        #expect(arena.isEmpty)
        #expect(arena.last == nil)
        for i: UInt32 in 0 ..< 100 {
            arena.append(i * 3)
        }
        #expect(arena.count == 100)
        #expect(arena.last == 297)
        arena[5] = 42
        #expect(arena[5] == 42)
        arena.removeLast(10)
        #expect(arena.count == 90)
        arena.truncate(to: 10)
        #expect(arena.count == 10)
        arena.removeAll()
        #expect(arena.isEmpty)
    }

    @Test func `Arena of UInt8 bulk append and slicing match Array`() {
        var arena = Arena<UInt8>(capacity: 4)
        arena.append("hello " as StaticString)
        arena.append(contentsOf: Array("world".utf8))
        arena.append(contentsOf: Array("!!!".utf8)[0 ..< 1])
        #expect(arena.bytes(from: 6) == Array("world!".utf8))
        #expect(arena.array == Array("hello world!".utf8))
    }
}
