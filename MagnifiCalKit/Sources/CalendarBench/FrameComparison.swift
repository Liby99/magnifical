import AppKit

extension CalendarBench {
    /// Compare the same offscreen sweep across revisions. Do not silently accept a
    /// missing appearance, a changed window size, or an empty capture directory.
    static func compareFrames(_ before: URL, _ after: URL, allowRounding: Bool) throws -> Bool {
        func names(_ directory: URL) throws -> Set<String> {
            let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            return Set(files.filter { $0.hasSuffix(".png") })
        }
        let old = try names(before), new = try names(after)
        guard !old.isEmpty, old == new else {
            print(
                "Capture sets differ or are empty. Missing \(old.subtracting(new).sorted()), added \(new.subtracting(old).sorted())"
            )
            return false
        }

        var failures = 0, rounded = 0
        for name in old.sorted() {
            let a = try Data(contentsOf: before.appendingPathComponent(name))
            let b = try Data(contentsOf: after.appendingPathComponent(name))
            guard let left = NSBitmapImageRep(data: a), let right = NSBitmapImageRep(data: b),
                  left.pixelsWide == right.pixelsWide, left.pixelsHigh == right.pixelsHigh,
                  left.colorSpace == right.colorSpace,
                  left.bitsPerSample == 8, right.bitsPerSample == 8, !left.isPlanar, !right.isPlanar,
                  left.bitmapFormat == right.bitmapFormat, left.bitsPerPixel == right.bitsPerPixel,
                  let lhs = left.bitmapData, let rhs = right.bitmapData else {
                print("\(name) invalid capture or incompatible image geometry")
                failures += 1
                continue
            }
            if a == b {
                continue
            }
            let bytes = left.bitsPerPixel / 8
            var count = 0, peak = 0
            for y in 0 ..< left.pixelsHigh {
                for x in 0 ..< left.pixelsWide {
                    let i = y * left.bytesPerRow + x * bytes
                    let j = y * right.bytesPerRow + x * bytes
                    var delta = 0
                    for c in 0 ..< bytes {
                        delta = max(delta, abs(Int(lhs[i + c]) - Int(rhs[j + c])))
                    }
                    if delta > 0 {
                        count += 1
                        peak = max(peak, delta)
                    }
                }
            }
            if count > 0 {
                print("\(name) changed \(count) pixels, peak channel delta \(peak)")
                // Permit only sparse single-unit raster noise, never a global tint change.
                if allowRounding, peak == 1, count * 10000 <= left.pixelsWide * left.pixelsHigh {
                    rounded += 1
                } else {
                    failures += 1
                }
            }
        }
        print("\(old.count) frames, \(rounded) within rounding allowance, \(failures) failed")
        return failures == 0
    }
}
