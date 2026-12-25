//
//  LUT3DCameraState.swift
//  TristimulatorLUTCore
//
//  Orbit camera for the 3D LUT preview, kept as plain values so it can be
//  shared between previews and saved to UserDefaults. Sanitising lives here
//  (and is unit tested); the shared store and the view are in the Quick Look
//  extension (QLLUT3DMetalView.swift).
//

import Foundation
import simd

struct LUT3DCameraState: Equatable, Sendable {
    var yaw: Float
    var pitch: Float
    var distance: Float
    /// Orbit / pan centre in the view's normalised model space.
    var target: SIMD3<Float>

    static let defaultYaw: Float = 0.62
    static let defaultPitch: Float = 0.42
    static let defaultDistance: Float = 3.1
    static let distanceRange: ClosedRange<Float> = 1.2...12
    static let pitchLimit: Float = 1.45
    static let maxPan: Float = 2

    static let `default` = LUT3DCameraState(yaw: defaultYaw, pitch: defaultPitch,
                                            distance: defaultDistance, target: .zero)

    /// The UserDefaults key the camera is saved under.
    static let defaultsKey = "LUT3DPreviewCamera"

    /// Wraps yaw to (-π, π], clamps pitch, distance and pan; non-finite fields fall back to defaults.
    func sanitized() -> LUT3DCameraState {
        let d = Self.default
        var s = self
        if !yaw.isFinite {
            s.yaw = d.yaw
        } else if yaw <= -.pi || yaw > .pi {
            s.yaw = atan2(sin(yaw), cos(yaw))    // only re-wrap when needed, so in-range values stay exact
        }
        s.pitch = pitch.isFinite ? min(max(pitch, -Self.pitchLimit), Self.pitchLimit) : d.pitch
        s.distance = distance.isFinite
            ? min(max(distance, Self.distanceRange.lowerBound), Self.distanceRange.upperBound) : d.distance
        if target.x.isFinite, target.y.isFinite, target.z.isFinite {
            let len = simd_length(target)
            s.target = len > Self.maxPan ? target * (Self.maxPan / len) : target
        } else {
            s.target = d.target
        }
        return s
    }

    /// True when the camera matches the default view within "tolerance"
    /// (yaw is compared around the circle, so -π and π count as equal).
    func isDefault(tolerance: Float = 1e-3) -> Bool {
        let d = Self.default
        let dy = yaw - d.yaw
        let yawDelta = abs(atan2(sin(dy), cos(dy)))
        return yawDelta <= tolerance
            && abs(pitch - d.pitch) <= tolerance
            && abs(distance - d.distance) <= tolerance
            && simd_length(target - d.target) <= tolerance
    }

    var isDefault: Bool { isDefault() }

    /// Property-list form saved in UserDefaults.
    var propertyList: [String: Double] {
        ["yaw": Double(yaw), "pitch": Double(pitch), "distance": Double(distance),
         "targetX": Double(target.x), "targetY": Double(target.y), "targetZ": Double(target.z)]
    }

    /// Reads a saved camera; missing or wrongly typed fields fall back to defaults, then sanitises.
    init(propertyList: Any?) {
        let dict = propertyList as? [String: Any] ?? [:]
        func value(_ key: String, _ fallback: Float) -> Float {
            if let n = dict[key] as? NSNumber { return n.floatValue }
            return fallback
        }
        let d = Self.default
        self = LUT3DCameraState(yaw: value("yaw", d.yaw), pitch: value("pitch", d.pitch),
                                distance: value("distance", d.distance),
                                target: SIMD3(value("targetX", 0), value("targetY", 0), value("targetZ", 0)))
            .sanitized()
    }

    init(yaw: Float, pitch: Float, distance: Float, target: SIMD3<Float>) {
        self.yaw = yaw
        self.pitch = pitch
        self.distance = distance
        self.target = target
    }

    static func load(from defaults: UserDefaults) -> LUT3DCameraState {
        LUT3DCameraState(propertyList: defaults.object(forKey: defaultsKey))
    }

    func save(to defaults: UserDefaults) {
        defaults.set(sanitized().propertyList, forKey: Self.defaultsKey)
    }
}
