// SpaceSwipe.swift — switch spaces with no animation by posting a fake trackpad swipe
//
// Ported from InstantSpaceSwitcher (https://github.com/jurplel/InstantSpaceSwitcher),
// Sources/ISS/ISS.c and event_serialize.c:
//
// MIT License
//
// Copyright (c) 2026 jurplel
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.
import CoreGraphics
import Foundation

/// The Dock commits a swipe on velocity alone, so one that barely travels but ends
/// very fast makes a real space switch with nothing to animate. No public API
/// describes these events: every field number and constant here was observed.
@MainActor
enum SpaceSwipe {
    enum Phase: Int64, CaseIterable {
        case began = 1, changed = 2, ended = 4
    }

    /// While swipes land, SkyLight reports the spaces passed on the way. Counting from
    /// one of those overshoots the last space, which blacks out the Dock on macOS 27.
    /// So until this long after the last swipe, count from where it was headed.
    private static let settle: CFTimeInterval = 1
    private static var lastSwipe: CFAbsoluteTime = 0
    private static var headedFor: [String: Int] = [:]

    // ponytail: only the display under the pointer, because the Dock swipes that one.
    // Reaching another display would mean warping the pointer there and back.
    static func go(_ spec: Any) -> Bool {
        guard CGPreflightPostEventAccess() else { return false }
        let row = Spaces.rowUnderPointer(Spaces.list())
        guard let shown = row.firstIndex(where: \.current) else { return false }
        let display = row[shown].display

        if CFAbsoluteTimeGetCurrent() - lastSwipe >= settle { headedFor.removeAll() }
        let from = headedFor[display].flatMap { row.indices.contains($0) ? $0 : nil } ?? shown
        guard let target = target(spec, in: row, from: from) else { return false }

        let steps = abs(target - from)
        for step in 0..<steps {
            guard swipe(right: target > from, steps: steps) else { return false }
            lastSwipe = CFAbsoluteTimeGetCurrent()
            headedFor[display] = from + (target > from ? step + 1 : -(step + 1))
        }
        return true
    }

    /// Position in `row` that `spec` asks for, or nil when it is not in there.
    static func target(_ spec: Any, in row: [SpaceInfo], from: Int) -> Int? {
        if let by = Spaces.relative(spec) {
            return row.indices.contains(from + by) ? from + by : nil
        }
        guard let space = Spaces.resolve(spec) else { return nil }
        return row.firstIndex { $0.id == space.id }
    }

    private static func swipe(right: Bool, steps: Int) -> Bool {
        // Build all of it before posting any of it: a swipe that begins and never
        // ends leaves the Dock waiting.
        var events: [CGEvent] = []
        for phase in Phase.allCases {
            if #available(macOS 27, *) {
                let natural = UserDefaults.standard.object(forKey: "com.apple.swipescrolldirection") as? Bool ?? true
                guard let event = modernEvent(phase, right: right, natural: natural),
                      let companion = CGEvent(source: nil) else { return false }
                // The Dock ignores the swipe without a plain gesture event beside it.
                companion.setIntegerValueField(Field.type, value: gestureType)
                events += [event, companion]
            } else {
                guard let event = legacyEvent(phase, right: right, steps: steps) else { return false }
                events.append(event)
            }
        }
        for event in events { event.post(tap: .cgSessionEventTap) }
        return true
    }

    // MARK: - Events

    private enum Field {
        static let type = CGEventField(rawValue: 55)!
        static let hidType = CGEventField(rawValue: 110)!
        static let swipeMask = CGEventField(rawValue: 115)!
        static let motion = CGEventField(rawValue: 123)!
        static let progress = CGEventField(rawValue: 124)!
        static let positionX = CGEventField(rawValue: 125)!
        static let positionY = CGEventField(rawValue: 126)!
        static let velocityX = CGEventField(rawValue: 129)!
        static let velocityY = CGEventField(rawValue: 130)!
        static let phase = CGEventField(rawValue: 132)!
        static let phaseAlias = CGEventField(rawValue: 134)!
        static let zoomDeltaY = CGEventField(rawValue: 138)!
        static let sourceAlias = CGEventField(rawValue: 169)!
    }

    private static let gestureType: Int64 = 29
    private static let dockControlType: Int64 = 30
    private static let dockSwipeHIDType: Int64 = 23
    private static let horizontal: Int64 = 1
    /// Smallest progress that survives 16.16 fixed point: a direction, and no travel.
    private static let nudge = 0.000016

    private static func dockSwipe(_ phase: Phase) -> CGEvent? {
        guard let event = CGEvent(source: nil) else { return nil }
        event.setIntegerValueField(Field.type, value: dockControlType)
        event.setIntegerValueField(Field.hidType, value: dockSwipeHIDType)
        event.setIntegerValueField(Field.phase, value: phase.rawValue)
        event.setIntegerValueField(Field.motion, value: horizontal)
        return event
    }

    /// Up to macOS 26 the fields are enough.
    static func legacyEvent(_ phase: Phase, right: Bool, steps: Int) -> CGEvent? {
        guard let event = dockSwipe(phase) else { return nil }
        let sign: Double = right ? 1 : -1
        let velocity = sign * 2000 * Double(steps)
        event.setDoubleValueField(Field.progress, value: sign * nudge)
        event.setDoubleValueField(Field.velocityX, value: velocity)
        event.setDoubleValueField(Field.velocityY, value: velocity)
        return event
    }

    /// macOS 27 also wants the raw HID record a real trackpad event carries. Its sign
    /// is reversed, and reverses again when natural scrolling is off.
    static func modernEvent(_ phase: Phase, right: Bool, natural: Bool) -> CGEvent? {
        guard let event = dockSwipe(phase) else { return nil }
        let sign: Double = right == natural ? -1 : 1
        event.setDoubleValueField(Field.progress, value: sign * nudge)
        event.setIntegerValueField(Field.phaseAlias, value: phase.rawValue)
        event.setDoubleValueField(Field.zoomDeltaY, value: 3)
        event.setDoubleValueField(Field.sourceAlias, value: Double(mach_absolute_time()))
        event.setDoubleValueField(Field.positionX, value: 0.1)
        if phase == .ended {
            event.setDoubleValueField(Field.velocityX, value: sign * 9999)
        }
        return attachHIDRecord(to: event)
    }

    /// Append the record as field 4205 of the serialized event, then read it back.
    private static func attachHIDRecord(to event: CGEvent) -> CGEvent? {
        guard var data = event.data as Data?, data.starts(with: [0, 0, 0, 2]) else { return nil }
        let record = hidRecord(for: event)
        withUnsafeBytes(of: UInt16(record.count).bigEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(4205).bigEndian) { data.append(contentsOf: $0) }
        data.append(record)
        return CGEvent(withDataAllocator: nil, data: data as CFData)
    }

    /// An IOHIDSystemQueueElement holding a fluid touch gesture, plus its velocity
    /// when it has one. Little-endian and packed.
    static func hidRecord(for event: CGEvent) -> Data {
        let phase = event.getIntegerValueField(Field.phase)
        let velocityX = event.getDoubleValueField(Field.velocityX)
        let velocityY = event.getDoubleValueField(Field.velocityY)
        let hasVelocity = velocityX != 0 || velocityY != 0 || phase == Phase.ended.rawValue

        var data = Data()
        func put<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        func putBase(size: UInt32, type: UInt32, options: UInt32, depth: UInt32) {
            put(size); put(type); put(options); put(depth)
        }

        // Header: timestamp, sender, options, attribute length, event count.
        put(event.timestamp == 0 ? mach_absolute_time() : UInt64(event.timestamp))
        put(UInt64(0)); put(UInt32(0)); put(UInt32(0)); put(UInt32(hasVelocity ? 2 : 1))

        putBase(size: 40, type: 23, options: UInt32(truncatingIfNeeded: phase & 0xFF) << 24, depth: 0)
        put(fixed(event.getDoubleValueField(Field.positionX)))
        put(fixed(event.getDoubleValueField(Field.positionY)))
        put(Int32(0))
        put(UInt32(truncatingIfNeeded: event.getIntegerValueField(Field.swipeMask)))
        put(UInt16(truncatingIfNeeded: event.getIntegerValueField(Field.motion)))
        put(UInt16(3)) // flavor: the Dock's primary gesture
        put(fixed(event.getDoubleValueField(Field.progress)))

        if hasVelocity {
            putBase(size: 28, type: 9, options: 0, depth: 1)
            put(fixed(velocityX)); put(fixed(velocityY)); put(Int32(0))
        }
        return data
    }

    /// 16.16 fixed point, keeping the sign of anything too small to represent.
    static func fixed(_ value: Double) -> Int32 {
        let fixed = Int32(clamping: Int(value * 65536))
        if fixed == 0, value != 0 { return value > 0 ? 1 : -1 }
        return fixed
    }
}
