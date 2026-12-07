import Foundation

// MPVKit's audio-only libmpv build omits osdep_utils-mac.c.
@_silgen_name("cfstr_from_cstr")
func cfstrFromCStr(_ value: UnsafePointer<CChar>?) -> CFString? {
    guard let value else { return nil }
    return CFStringCreateWithCString(nil, value, CFStringBuiltInEncodings.UTF8.rawValue)
}
