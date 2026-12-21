// SPDX-License-Identifier: GPL-3.0-or-later
import ApplicationServices

extension AXUIElement {
    func get<T>(_ attribute: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success else { return nil }
        return value as? T
    }

    /// Several attributes in one round trip to the app. Missing ones come back as error placeholders,
    /// which fail the caller's `as?` cast. nil if the app didn't answer.
    func get(_ attributes: [String]) -> [Any]? {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(self, attributes as CFArray, AXCopyMultipleAttributeOptions(), &values) == .success,
              let result = values as? [Any], result.count == attributes.count else { return nil }
        return result
    }

    func set(_ attribute: String, _ value: CFTypeRef) {
        AXUIElementSetAttributeValue(self, attribute as CFString, value)
    }

    var pid: pid_t {
        var pid: pid_t = 0
        AXUIElementGetPid(self, &pid)
        return pid
    }
}
