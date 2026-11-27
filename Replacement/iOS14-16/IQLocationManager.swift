//
//  IQLocationManager.swift  (iOS 14+ version, for apps that still support iOS < 17)
//
//  Drop-in replacement for the archived Objective-C IQLocationManager.
//  Copy this single file into your project. Requires iOS 14+ (Swift concurrency back-deployment).
//
//  Your Info.plist needs NSLocationWhenInUseUsageDescription.
//
//  Based on CLLocationManager + delegate. The public API is identical to the
//  iOS 17+ version in ../iOS17+/, so you can swap one file for the other.
//

//  CAVEAT: not yet validated at runtime on device.
//
import CoreLocation

@MainActor
public final class IQLocationManager: NSObject, @preconcurrency CLLocationManagerDelegate {

    public static let shared = IQLocationManager()

    public enum Status: Sendable {
        /// The user has not been asked yet (and has not declined your own pre-prompt).
        case notDetermined
        /// The user declined your own pre-prompt (see `softDenied`).
        case softDenied
        /// Denied or restricted at system level, or location services are off.
        case denied
        case authorized
    }

    public enum LocationError: Error, Sendable {
        case denied
        /// Timed out and no fresh measurement (within `maxAge`) was received.
        case timeout
    }

    // MARK: - Defaults (same as the old library)

    nonisolated public static let defaultAccuracy: CLLocationAccuracy = kCLLocationAccuracyHundredMeters
    nonisolated public static let defaultTimeout: TimeInterval = 5
    nonisolated public static let defaultMaxAge: TimeInterval = 300

    // MARK: - State

    private let manager = CLLocationManager()
    private var inFlight: Task<CLLocation, Error>?
    private var updates: AsyncThrowingStream<CLLocation, Error>.Continuation?
    private var authWaiters: [CheckedContinuation<Void, Never>] = []
    private let defaults = UserDefaults.standard

    // Same keys as the old library, so existing stored values keep working.
    private let lastKnownKey = "kIQLocationLastKnownLocation"
    private let softDeniedKey = "kIQLocationSoftDenied"

    private override init() {
        super.init()
        manager.delegate = self
    }

    /// Last location that met the requested accuracy. Persisted across launches.
    public private(set) var lastKnown: CLLocation? {
        get {
            guard let data = defaults.data(forKey: lastKnownKey) else { return nil }
            return try? NSKeyedUnarchiver.unarchivedObject(ofClass: CLLocation.self, from: data)
        }
        set {
            guard let newValue,
                  let data = try? NSKeyedArchiver.archivedData(withRootObject: newValue, requiringSecureCoding: true)
            else { return }
            defaults.set(data, forKey: lastKnownKey)
        }
    }

    /// Set to true when the user declines YOUR pre-prompt (the "soft" ask).
    /// Show the pre-prompt yourself when `status == .notDetermined`.
    public var softDenied: Bool {
        get { defaults.bool(forKey: softDeniedKey) }
        set { defaults.set(newValue, forKey: softDeniedKey) }
    }

    public var status: Status {
        switch manager.authorizationStatus {
        case .notDetermined: return softDenied ? .softDenied : .notDetermined
        case .restricted, .denied: return .denied
        default: return .authorized
        }
    }

    // MARK: - Public API

    /// Returns a location meeting `accuracy` (meters of horizontal accuracy).
    ///
    /// - Returns immediately if `lastKnown` is younger than `maxAge`.
    /// - Asks for system permission if not determined yet (the timeout only starts afterwards).
    /// - On timeout returns the best measurement younger than `maxAge`, or throws `.timeout`.
    /// - Concurrent calls share one measurement; later callers' parameters and `progress` are ignored.
    ///
    /// - Parameter progress: called with every valid intermediate measurement.
    public func currentLocation(
        accuracy: CLLocationAccuracy = defaultAccuracy,
        timeout: TimeInterval = defaultTimeout,
        maxAge: TimeInterval = defaultMaxAge,
        progress: (@MainActor (CLLocation) -> Void)? = nil
    ) async throws -> CLLocation {

        if let cached = lastKnown, -cached.timestamp.timeIntervalSinceNow <= maxAge {
            return cached
        }
        if let inFlight {
            return try await inFlight.value
        }

        let task = Task {
            try await self.measure(accuracy: accuracy, timeout: timeout, maxAge: maxAge, progress: progress)
        }
        inFlight = task
        defer { inFlight = nil }
        return try await task.value
    }

    // MARK: - Internals

    private func ensureAuthorized() async throws {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
            while manager.authorizationStatus == .notDetermined {
                await withCheckedContinuation { authWaiters.append($0) }
            }
        }
        switch manager.authorizationStatus {
        case .denied, .restricted: throw LocationError.denied
        default: break
        }
    }

    private func locationStream() -> AsyncThrowingStream<CLLocation, Error> {
        let (stream, continuation) = AsyncThrowingStream<CLLocation, Error>.makeStream()
        updates = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in
                self?.manager.stopUpdatingLocation()
                self?.updates = nil
            }
        }
        manager.startUpdatingLocation()
        return stream
    }

    private func measure(
        accuracy: CLLocationAccuracy,
        timeout: TimeInterval,
        maxAge: TimeInterval,
        progress: (@MainActor (CLLocation) -> Void)?
    ) async throws -> CLLocation {

        try await ensureAuthorized()
        manager.desiredAccuracy = accuracy

        enum Outcome { case found(CLLocation), timedOut, ended }
        var best: CLLocation?
        let stream = locationStream()

        let outcome = try await withThrowingTaskGroup(of: Outcome.self) { group in
            group.addTask { @MainActor in
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return .timedOut
            }
            group.addTask { @MainActor in
                for try await location in stream {
                    guard location.horizontalAccuracy >= 0 else { continue }
                    progress?(location)
                    // Ignore cached/stale measurements
                    guard -location.timestamp.timeIntervalSinceNow <= maxAge else { continue }
                    if best == nil || location.horizontalAccuracy < best!.horizontalAccuracy {
                        best = location
                    }
                    if location.horizontalAccuracy <= accuracy { return .found(location) }
                }
                return .ended
            }
            defer { group.cancelAll() }
            return try await group.next() ?? .ended
        }

        switch outcome {
        case .found(let location):
            lastKnown = location
            return location
        case .timedOut, .ended:
            if let best { return best }
            throw LocationError.timeout
        }
    }

    // MARK: - CLLocationManagerDelegate

    public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        locations.forEach { updates?.yield($0) }
    }

    public func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // .locationUnknown just means "no fix yet", keep waiting.
        if (error as? CLError)?.code == .locationUnknown { return }
        updates?.finish(throwing: error)
    }

    public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let waiters = authWaiters
        authWaiters = []
        waiters.forEach { $0.resume() }
        switch manager.authorizationStatus {
        case .denied, .restricted: updates?.finish(throwing: LocationError.denied)
        default: break
        }
    }
}
