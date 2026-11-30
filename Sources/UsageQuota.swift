import Foundation

struct UsageReservation {
    fileprivate let id: UUID
    fileprivate let metered: Bool

    fileprivate init(metered: Bool) {
        id = UUID()
        self.metered = metered
    }
}

final class UsageQuota: ObservableObject {
    static let dailyFreeLimit = 2
    static let shared = UsageQuota()

    @Published private(set) var remaining = UsageQuota.dailyFreeLimit
    @Published private(set) var isUnlimited = false

    private let defaults: UserDefaults
    private let now: () -> Date
    private let lock = NSLock()
    private var reservations: Set<UUID> = []
    private var hasLifetime = false
    private var subscriptionExpiration: Date?

    private let dayKey = "UsageQuota.Day"
    private let usedKey = "UsageQuota.Used"

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
        lock.lock()
        updateDayLocked()
        let snapshot = snapshotLocked()
        lock.unlock()
        remaining = snapshot.remaining
        isUnlimited = snapshot.unlimited
    }

    var currentRemaining: Int {
        lock.lock()
        defer { lock.unlock() }
        updateDayLocked()
        return snapshotLocked().remaining
    }

    var currentIsUnlimited: Bool {
        lock.lock()
        defer { lock.unlock() }
        updateDayLocked()
        return isUnlimitedLocked()
    }

    func reserve() -> UsageReservation? {
        lock.lock()
        defer { lock.unlock() }
        updateDayLocked()
        if isUnlimitedLocked() {
            publishLocked()
            return UsageReservation(metered: false)
        }
        let used = max(0, defaults.integer(forKey: usedKey))
        guard used + reservations.count < Self.dailyFreeLimit else {
            publishLocked()
            return nil
        }
        let reservation = UsageReservation(metered: true)
        reservations.insert(reservation.id)
        publishLocked()
        return reservation
    }

    func commit(_ reservation: UsageReservation) {
        guard reservation.metered else { return }
        lock.lock()
        defer { lock.unlock() }
        updateDayLocked()
        if reservations.remove(reservation.id) != nil {
            let used = max(0, defaults.integer(forKey: usedKey)) + 1
            defaults.set(used, forKey: usedKey)
        }
        publishLocked()
    }

    func cancel(_ reservation: UsageReservation) {
        guard reservation.metered else { return }
        lock.lock()
        defer { lock.unlock() }
        updateDayLocked()
        reservations.remove(reservation.id)
        publishLocked()
    }

    func setEntitlement(lifetime: Bool, subscriptionExpiration: Date?) {
        lock.lock()
        defer { lock.unlock() }
        let wasUnlimited = isUnlimitedLocked()
        hasLifetime = lifetime
        self.subscriptionExpiration = subscriptionExpiration
        if wasUnlimited != isUnlimitedLocked() {
            reservations.removeAll()
        }
        publishLocked()
    }

    private func updateDayLocked() {
        let day = Calendar.current.startOfDay(for: now()).timeIntervalSince1970
        guard defaults.object(forKey: dayKey) == nil || defaults.double(forKey: dayKey) != day else { return }
        defaults.set(day, forKey: dayKey)
        defaults.set(0, forKey: usedKey)
        reservations.removeAll()
    }

    private func isUnlimitedLocked() -> Bool {
        hasLifetime || (subscriptionExpiration?.timeIntervalSince1970 ?? 0) > now().timeIntervalSince1970
    }

    private func snapshotLocked() -> (remaining: Int, unlimited: Bool) {
        let unlimited = isUnlimitedLocked()
        let used = max(0, defaults.integer(forKey: usedKey))
        return (unlimited ? Self.dailyFreeLimit : max(0, Self.dailyFreeLimit - used - reservations.count), unlimited)
    }

    private func publishLocked() {
        let snapshot = snapshotLocked()
        DispatchQueue.main.async { [weak self] in
            self?.remaining = snapshot.remaining
            self?.isUnlimited = snapshot.unlimited
        }
    }
}
