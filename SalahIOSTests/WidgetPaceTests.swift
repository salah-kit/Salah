import Foundation
import Synchronization
import Testing

/// How the widget extension spreads its work when iOS asks for many sizes in a row.
@Suite("iOS widget pace")
struct WidgetPaceTests {
  /// What iOS records: this many seconds of processor time within any 20.
  nonisolated static let recorded = 16.0

  /// One reload, in billions of instructions, as counted with iOS 27 and the Home Screen tinted.
  nonisolated struct Reload: Sendable {
    /// Inline, circular, rectangular, small, medium and large.
    var sizes: [Double]
    /// The same reload in Salah 1.0.0, all together.
    var before: Double
  }

  /// After a restart iOS reloads every size twice in a row. The second time it draws the Lock
  /// Screen's sizes in two looks.
  nonisolated struct Restart: Sendable, CustomTestStringConvertible {
    var testDescription: String
    var first: Reload
    var second: Reload

    static let usual = Restart(
      testDescription: "Salah speaks the iPhone's language",
      first: Reload(sizes: [6.1, 2.8, 2.9, 3.1, 4.1, 5.0], before: 90),
      second: Reload(sizes: [6.1, 5.9, 6.1, 3.1, 4.1, 5.0], before: 160))
    static let arabic = Restart(
      testDescription: "Salah speaks Arabic on an iPhone in English",
      first: Reload(sizes: [5.1, 5.0, 5.9, 5.1, 6.7, 7.8], before: 105),
      second: Reload(sizes: [4.0, 8.3, 10.4, 5.1, 6.7, 7.8], before: 175))
  }

  /// Billions of instructions in a second: an iPhone's performance cores, a Mac's efficiency cores
  /// and an iPhone 13's, and cores half as fast as those two.
  nonisolated static let fastCore = 9.0
  nonisolated static let slowCores = [3.0, 2.6]
  nonisolated static let halfAsFast = [1.5, 1.3]

  /// Billions of instructions it takes to write all 64 alerts anew, with something to spare.
  nonisolated static let alerts = 3.0

  /// The extension's process on one core. A reload asks it for a size, draws that, and asks for the
  /// next.
  private struct Process {
    private final class Clock: Sendable {
      let moment = Mutex(IOSWidgetPace.Moment(time: .now, used: .zero))
    }

    private let speed: Double
    private let isPaced: Bool
    private let clock: Clock
    private let pace: IOSWidgetPace
    private var time = 0.0
    private var work: [Range<Double>] = []

    init(speed: Double, isPaced: Bool = true) {
      let clock = Clock()
      self.speed = speed
      self.isPaced = isPaced
      self.clock = clock
      pace = IOSWidgetPace(moment: { clock.moment.withLock { $0 } })
    }

    /// Nothing happens for a while.
    mutating func rest(_ seconds: Double) {
      time += seconds
      clock.moment.withLock { $0.time += .seconds(seconds) }
    }

    /// The process works, for a size or for something else, or for both on two cores at once.
    mutating func work(_ instructions: Double, besides: Double = 0) {
      for instructions in [instructions, besides] where instructions > 0 {
        let seconds = instructions / speed
        work.append(time..<time + seconds)
        clock.moment.withLock { $0.used += .seconds(seconds) }
      }
      rest(instructions / speed)
    }

    /// Draws the sizes, and says how long each one waited. During one of them the process also
    /// renews the alerts.
    @discardableResult
    mutating func reload(_ sizes: [Double], alertsDuring renewal: Int? = nil) -> [Double] {
      sizes.enumerated().map { index, size in
        let wait = isPaced ? pace.wait() / .seconds(1) : 0
        rest(wait)
        pace.begin()
        work(size, besides: index == renewal ? WidgetPaceTests.alerts : 0)
        return wait
      }
    }

    /// Both reloads after a restart, and one more half a minute later.
    @discardableResult
    mutating func restart(
      _ restart: Restart, in order: [Int], alertsDuring renewal: Int? = nil
    ) -> [[Double]] {
      let second = order.map { restart.second.sizes[$0] }
      let waits = [
        reload(order.map { restart.first.sizes[$0] }, alertsDuring: renewal),
        reload(second.reversed(), alertsDuring: renewal.map { $0 - order.count }),
      ]
      rest(30)
      return waits + [reload(second)]
    }

    /// The most processor time within any 20 seconds.
    var busiest: Double {
      var most = 0.0
      for end in work.map(\.upperBound) {
        var sum = 0.0
        for work in work where work.lowerBound < end && work.upperBound > end - 20 {
          sum += min(work.upperBound, end) - max(work.lowerBound, end - 20)
        }
        most = max(most, sum)
      }
      return most
    }
  }

  /// iOS asks for the sizes in no fixed order.
  nonisolated static let orders = orders(of: Array(0..<6))
  nonisolated static func orders(of sizes: [Int]) -> [[Int]] {
    guard sizes.count > 1 else { return [sizes] }
    return sizes.indices.flatMap { index in
      var others = sizes
      let first = others.remove(at: index)
      return orders(of: others).map { [first] + $0 }
    }
  }

  @Test(arguments: [Restart.usual, .arabic], [fastCore] + slowCores + halfAsFast)
  func aRestartStaysBelowWhatIOSRecords(restart: Restart, speed: Double) throws {
    let busiest = Self.orders.map { order in
      var process = Process(speed: speed)
      process.restart(restart, in: order)
      return process.busiest
    }
    #expect(try #require(busiest.max()) < Self.recorded)
  }

  /// What the test above is worth.
  @Test(arguments: slowCores + halfAsFast)
  func withoutWaitingARestartIsRecorded(speed: Double) {
    var process = Process(speed: speed, isPaced: false)
    process.restart(.arabic, in: Self.orders[0])
    #expect(process.busiest > Self.recorded)
  }

  /// The alerts are renewed in the same process, on top of any size.
  @Test(arguments: [Restart.usual, .arabic], [fastCore] + slowCores)
  func aRestartThatRenewsTheAlertsStaysBelowItToo(restart: Restart, speed: Double) throws {
    let busiest = Self.orders.enumerated().map { index, order in
      var process = Process(speed: speed)
      process.restart(restart, in: order, alertsDuring: index % 12)
      return process.busiest
    }
    #expect(try #require(busiest.max()) < Self.recorded)
  }

  /// iOS shows a reload once every size is drawn. So someone who changes a setting would wait for
  /// all of them.
  @Test(arguments: [fastCore] + slowCores)
  func aChangedSettingNeverWaits(speed: Double) {
    let longest = Self.orders.flatMap { order in
      var process = Process(speed: speed)
      return process.reload(order.map { Restart.usual.first.sizes[$0] })
    }.max()
    #expect(longest == 0)
  }

  /// The first reload after a restart brings the new faces, and the second the same once more.
  @Test(arguments: [Restart.usual, .arabic], [fastCore, slowCores[0]])
  func afterARestartOnlyTheSecondReloadWaits(restart: Restart, speed: Double) {
    let waits = Self.orders.map { order in
      var process = Process(speed: speed)
      return process.restart(restart, in: order).map { $0.reduce(0, +) }
    }
    #expect(waits.allSatisfy { $0[0] == 0 })
    #expect(speed == Self.fastCore || waits.allSatisfy { $0[1] > 0 })
  }

  /// Salah 1.0.0 never rested and drew far more, and its widgets came. With its waits a reload
  /// still has to be done sooner, on the same core.
  @Test(arguments: [Restart.usual, .arabic], [fastCore] + slowCores + halfAsFast)
  func everyReloadIsDoneSoonerThanBefore(restart: Restart, speed: Double) {
    let reloads = [restart.first, restart.second, restart.second]
    let isSooner = Self.orders.map { order in
      var process = Process(speed: speed)
      return zip(process.restart(restart, in: order), reloads).allSatisfy { waits, reload in
        let seconds = waits.reduce(0, +) + reload.sizes.reduce(0, +) / speed
        return seconds < reload.before / speed
      }
    }
    #expect(isSooner.allSatisfy { $0 })
  }

  /// The extension can have renewed the alerts or drawn a Live Activity before, for as long as it
  /// likes. Someone who adds a widget sees it at once.
  @Test func theFirstSizeNeverWaits() {
    var process = Process(speed: 1)
    process.work(19)
    #expect(process.reload([1]) == [0])
  }

  /// What came before a minute's rest doesn't count, also not how dear it was.
  @Test(arguments: slowCores + halfAsFast)
  func aRestedExtensionWaitsAsLittleAsANewOne(speed: Double) {
    var rested = Process(speed: speed)
    rested.restart(.arabic, in: Self.orders[0])
    rested.rest(60)
    var new = Process(speed: speed)
    let sizes = Restart.usual.second.sizes
    for (waits, least) in zip(rested.reload(sizes), new.reload(sizes)) {
      #expect(abs(waits - least) < 0.001)
    }
  }

  /// A widget that's never answered would be worse than what iOS records.
  @Test(arguments: slowCores + halfAsFast + [0.3])
  func noWaitIsLongerThanItTakesToMakeRoom(speed: Double) throws {
    let longest = Self.orders.flatMap { order in
      var process = Process(speed: speed)
      return process.restart(.arabic, in: order).joined()
    }.max()
    let dearest = try #require(Restart.arabic.second.sizes.max()) / speed
    #expect(try #require(longest) <= min(20, 6 + dearest) + 0.001)
  }
}
