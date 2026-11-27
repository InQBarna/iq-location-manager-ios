//
//  IQLocationManager.swift  (iOS 17+ version)
//
//  Drop-in replacement for the archived Objective-C IQLocationManager.
//  Copy this single file into your project. Requires iOS 17+.
//
//  Your Info.plist needs NSLocationWhenInUseUsageDescription.
//
//  Based on CLLocationUpdate.liveUpdates(). The public API is identical to the
//  iOS 14+ version in ../iOS14-16/, so you can swap one file for the other.
//

//  CAVEATS (not yet validated at runtime on device):
//   - Permission wait polls authorizationStatus every 200 ms (see ensureAuthorized()).
//   - liveUpdates() has no desiredAccuracy: `accuracy` only filters horizontalAccuracy, so battery
//     use may be higher than a tuned CLLocationManager request.
//
import CoreLocation

@MainActor
public final class IQLocationManager {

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
    private let defaults = UserDefaults.standard

    // Same keys as the old library, so existing stored values keep working.
    private let lastKnownKey = "kIQLocationLastKnownLocation"
    private let softDeniedKey = "kIQLocationSoftDenied"

    private init() {}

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
            // Poll instead of using a delegate: keeps this file delegate-free and the wait is
            // bounded by the user answering the system prompt.
            while manager.authorizationStatus == .notDetermined {
                try await Task.sleep(for: .milliseconds(200))
            }
        }
        switch manager.authorizationStatus {
        case .denied, .restricted: throw LocationError.denied
        default: break
        }
    }

    private func measure(
        accuracy: CLLocationAccuracy,
        timeout: TimeInterval,
        maxAge: TimeInterval,
        progress: (@MainActor (CLLocation) -> Void)?
    ) async throws -> CLLocation {

        try await ensureAuthorized()

        enum Outcome { case found(CLLocation), timedOut, ended }
        var best: CLLocation?

        let outcome = try await withThrowingTaskGroup(of: Outcome.self) { group in
            group.addTask { @MainActor in
                try await Task.sleep(for: .seconds(timeout))
                return .timedOut
            }
            group.addTask { @MainActor in
                for try await update in CLLocationUpdate.liveUpdates() {
                    // Permission revoked mid-measurement (these flags exist on iOS 18+ only)
                    if #available(iOS 18, *),
                       update.authorizationDenied || update.authorizationDeniedGlobally || update.authorizationRestricted {
                        throw LocationError.denied
                    }
                    guard let location = update.location, location.horizontalAccuracy >= 0 else { continue }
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
}
