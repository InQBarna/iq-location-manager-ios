# IQLocationManager

> ## ⚠️ Archived
> This library is no longer maintained. It is Objective-C, targets iOS 7, and relies on APIs that
> have been deprecated for years (`UIAlertView`, the class-level `authorizationStatus`, …).
> Modern Core Location (async/await, `CLLocationUpdate`) covers most of what it did.
>
> **The small part that is still worth having lives in [`Replacement/`](Replacement/): a single
> Swift file you copy into your project.** Pick the one that matches your deployment target.

## Replacement

> ### ⚠️ Not yet validated at runtime
> The replacement files typecheck in Swift 5 and 6 mode, but they have **not been run on a device or
> simulator** yet. Test in your app before shipping, and be aware of two known caveats:
>
> 1. **iOS 17+ file – permission wait is polled.** While the system permission prompt is showing, it
>    polls `authorizationStatus` every 200 ms instead of using a delegate (to keep the file
>    delegate-free). It works by design, but it is a small hack.
> 2. **iOS 17+ file – accuracy is only a filter.** `CLLocationUpdate.liveUpdates()` has no
>    `desiredAccuracy` setting, so `accuracy` only filters on `horizontalAccuracy`; the hardware is
>    not tuned for it. Expect possibly higher battery use than the old library's tuned request.
>    The iOS 14–16 file does set `desiredAccuracy`.

| Your minimum iOS | File | Built on |
|---|---|---|
| iOS 17+ | [`Replacement/iOS17+/IQLocationManager.swift`](Replacement/iOS17+/IQLocationManager.swift) | `CLLocationUpdate.liveUpdates()` |
| iOS 14 – 16 | [`Replacement/iOS14-16/IQLocationManager.swift`](Replacement/iOS14-16/IQLocationManager.swift) | `CLLocationManager` + delegate |

Both expose the same API, so moving from one to the other when you raise your deployment target is
just swapping the file. Add `NSLocationWhenInUseUsageDescription` to your Info.plist.

```swift
// Same defaults as the old library: 100 m accuracy, 5 s timeout, 300 s max age
let location = try await IQLocationManager.shared.currentLocation()

// Custom, with intermediate results
let location = try await IQLocationManager.shared.currentLocation(
    accuracy: kCLLocationAccuracyNearestTenMeters,
    timeout: 10,
    maxAge: 60,
    progress: { partial in print("partial:", partial.horizontalAccuracy) }
)
```

What it keeps from the old library:

- Returns the first measurement that meets the requested accuracy, ignoring invalid and stale ones.
- On timeout, returns the best fresh measurement it got (or throws `.timeout`).
- Persists the last accurate location and returns it immediately while it is younger than `maxAge`.
- Asks for system permission when needed; the timeout starts only after the user answers.
- Concurrent calls share one measurement (the old version dropped the first caller's completion).
- `status` / `softDenied` for your own pre-permission prompt. Show your own dialog when
  `status == .notDetermined`, set `softDenied = true` if the user declines, then call
  `currentLocation()` if they accept. The UI is now yours instead of a built-in `UIAlertView`.
- Same `UserDefaults` keys as before, so stored values carry over.

Differences to be aware of:

- `async throws` replaces the completion/progress blocks. `IQLocationResult` becomes
  `IQLocationManager.LocationError` (`.denied`, `.timeout`) plus `Status`.
- `accuracy` is a threshold on `horizontalAccuracy` (meters). The iOS 17+ version does not set
  `desiredAccuracy` on the hardware (`liveUpdates` has no such knob); the iOS 14–16 version does.
- Only "When In Use" authorization is requested. For "Always", request it yourself.
- Reverse geocoding is not included; use `CLGeocoder` (or `MKReverseGeocodingRequest` on iOS 26+) directly.

## Legacy Objective-C version

The original code is kept in `IQLocationManager/` for projects that still depend on the pod.
It will receive no further updates.

## License

MIT, see [LICENSE](LICENSE). This applies to both the legacy Objective-C code and the Swift
replacement files, which you are free to copy and modify.
