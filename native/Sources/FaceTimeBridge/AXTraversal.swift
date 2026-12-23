import AppKit
import ApplicationServices
import Foundation

let knownBundleIDs: Set<String> = [
    "com.apple.mobilephone",
    "com.apple.FaceTime",
    "com.apple.CoreServicesUIAgent",
    "com.apple.UIKitSystem",
    "com.apple.notificationcenterui",
]

let knownProcessNames: Set<String> = [
    "Phone",
    "FaceTime",
    "CoreServicesUIAgent",
    "UIKitSystem",
    "FaceTimeNotificationViewBridge",
    "FaceTimeNotificationViewBridgeService",
    "FaceTimeNotificationService",
    "FaceTimeNotificationExtension",
    "NotificationCenter",
    "Notification Center",
]

private let maximumNodesPerProcess = 400
private let maximumDepth = 12
// Menus are never call UI; pruning them keeps banner rows inside the node budget
// (found live: Answer at BFS index 194 behind ~150 menu nodes).
private let prunedRoles: Set<String> = [kAXMenuBarRole as String, kAXMenuRole as String, kAXMenuBarItemRole as String]
private let messagingTimeout: Float = 1.0
private let maximumCallSubtreeNodes = 800
private let maximumOverflowPeeks = 2_000

private func copyAttribute(_ element: AXUIElement, _ attribute: CFString) -> AnyObject? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
    return value
}

private func textAttribute(_ element: AXUIElement, _ attribute: CFString) -> String {
    guard let value = copyAttribute(element, attribute) else { return "" }
    if let string = value as? String { return String(string.prefix(240)) }
    if let number = value as? NSNumber { return String(number.stringValue.prefix(240)) }
    return ""
}

private func boolAttribute(_ element: AXUIElement, _ attribute: CFString) -> Bool {
    (copyAttribute(element, attribute) as? NSNumber)?.boolValue ?? false
}

private func actionNames(_ element: AXUIElement) -> [String] {
    var names: CFArray?
    guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
    return names as? [String] ?? []
}

private func children(_ element: AXUIElement) -> [AXUIElement] {
    copyAttribute(element, kAXChildrenAttribute as CFString) as? [AXUIElement] ?? []
}

private func readNode(_ element: AXUIElement, parentIndex: Int?) -> AXNode {
    AXNode(
        element: element,
        role: textAttribute(element, kAXRoleAttribute as CFString),
        identifier: textAttribute(element, kAXIdentifierAttribute as CFString),
        title: textAttribute(element, kAXTitleAttribute as CFString),
        description: textAttribute(element, kAXDescriptionAttribute as CFString),
        value: textAttribute(element, kAXValueAttribute as CFString),
        help: textAttribute(element, kAXHelpAttribute as CFString),
        enabled: boolAttribute(element, kAXEnabledAttribute as CFString),
        actions: actionNames(element),
        parentIndex: parentIndex
    )
}

struct ProcessRecord {
    let pid: pid_t
    let uid: uid_t
    let executablePath: String
}

struct CallSurfaceProcess {
    let pid: pid_t
    let name: String
    let bundleID: String
}

struct BundleIdentifierCache {
    private struct Key: Hashable {
        let pid: pid_t
        let executablePath: String
    }

    private var known: [Key: String] = [:]

    mutating func identifiers(
        for records: [ProcessRecord],
        resolve: (ProcessRecord) -> String
    ) -> [pid_t: String] {
        var current: [Key: String] = [:]
        var identifiers: [pid_t: String] = [:]
        for record in records {
            let key = Key(pid: record.pid, executablePath: record.executablePath)
            let identifier = known[key] ?? resolve(record)
            identifiers[record.pid] = identifier
            let name = (record.executablePath as NSString).lastPathComponent
            if !identifier.isEmpty || !knownProcessNames.contains(name) { current[key] = identifier }
        }
        known = current
        return identifiers
    }
}

nonisolated(unsafe) private var bundleIdentifierCache = BundleIdentifierCache()

func callSurfaceProcesses(
    _ records: [ProcessRecord],
    currentUID: uid_t,
    bundleID: (ProcessRecord) -> String
) -> [CallSurfaceProcess] {
    var seen = Set<pid_t>()
    return records.compactMap { record in
        guard record.pid > 0, record.uid == currentUID, !seen.contains(record.pid) else { return nil }
        let name = (record.executablePath as NSString).lastPathComponent
        let identifier = bundleID(record)
        guard knownProcessNames.contains(name) || knownBundleIDs.contains(identifier) else { return nil }
        seen.insert(record.pid)
        return CallSurfaceProcess(pid: record.pid, name: name, bundleID: identifier)
    }
}

private func userProcessRecords(uid: uid_t) -> [ProcessRecord] {
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(bitPattern: uid)]
    var size = 0
    guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return [] }
    size += 64 * MemoryLayout<kinfo_proc>.stride
    var buffer = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
    guard sysctl(&mib, u_int(mib.count), &buffer, &size, nil, 0) == 0 else { return [] }
    let path = UnsafeMutablePointer<CChar>.allocate(capacity: Int(MAXPATHLEN))
    defer { path.deallocate() }
    return buffer.prefix(size / MemoryLayout<kinfo_proc>.stride).compactMap { process in
        let pid = process.kp_proc.p_pid
        guard proc_pidpath(pid, path, UInt32(MAXPATHLEN)) > 0 else { return nil }
        return ProcessRecord(pid: pid, uid: process.kp_eproc.e_ucred.cr_uid, executablePath: String(cString: path))
    }
}

private func enclosingBundleIdentifier(_ executablePath: String) -> String {
    var url = URL(fileURLWithPath: executablePath)
    for _ in 0..<4 {
        url.deleteLastPathComponent()
        if ["app", "appex", "xpc"].contains(url.pathExtension) {
            return Bundle(url: url)?.bundleIdentifier ?? ""
        }
    }
    return ""
}

private func discoverApplications() -> [CallSurfaceProcess] {
    let uid = getuid()
    let records = userProcessRecords(uid: uid)
    let identifiers = bundleIdentifierCache.identifiers(for: records) { record in
        NSRunningApplication(processIdentifier: record.pid)?.bundleIdentifier
            ?? enclosingBundleIdentifier(record.executablePath)
    }
    return callSurfaceProcesses(records, currentUID: uid) { identifiers[$0.pid] ?? "" }
}

private func opensCallSubtree(_ node: AXNode) -> Bool {
    node.identifier == "FACETIME_NOTIFICATION" || node.texts.contains { semanticContains($0, "FaceTime") }
}

func breadthFirstNodes<Element>(
    root: Element,
    children: (Element) -> [Element],
    read: (Element, Int?) -> AXNode
) -> [AXNode] {
    var queue: [(element: Element, depth: Int, parentIndex: Int?, inCall: Bool, peeked: AXNode?)] = [(root, 0, nil, false, nil)]
    var generalQueued = 1
    var callQueued = 0
    var overflowPeeks = 0
    var cursor = 0
    var nodes: [AXNode] = []
    while cursor < queue.count {
        let entry = queue[cursor]
        cursor += 1
        let nodeIndex = nodes.count
        let node = entry.peeked.map {
            AXNode(element: $0.element, role: $0.role, identifier: $0.identifier, title: $0.title,
                   description: $0.description, value: $0.value, help: $0.help,
                   enabled: $0.enabled, actions: $0.actions, parentIndex: entry.parentIndex)
        } ?? read(entry.element, entry.parentIndex)
        nodes.append(node)
        if entry.depth >= maximumDepth || prunedRoles.contains(node.role) { continue }
        let inCall = entry.inCall || opensCallSubtree(node)
        for child in children(entry.element) {
            if inCall {
                guard callQueued < maximumCallSubtreeNodes else { break }
                callQueued += 1
                queue.append((child, entry.depth + 1, nodeIndex, true, nil))
            } else if generalQueued < maximumNodesPerProcess {
                generalQueued += 1
                queue.append((child, entry.depth + 1, nodeIndex, false, nil))
            } else {
                guard overflowPeeks < maximumOverflowPeeks, callQueued < maximumCallSubtreeNodes else { break }
                overflowPeeks += 1
                let peeked = read(child, nodeIndex)
                guard opensCallSubtree(peeked) else { continue }
                callQueued += 1
                queue.append((child, entry.depth + 1, nodeIndex, true, peeked))
            }
        }
    }
    return nodes
}

func scanAccessibility() -> AXSnapshot {
    let surfaces = discoverApplications().map { application -> AXSurface in
        let root = AXUIElementCreateApplication(application.pid)
        AXUIElementSetMessagingTimeout(root, messagingTimeout)
        let nodes = breadthFirstNodes(root: root, children: children) { element, parentIndex in
            readNode(element, parentIndex: parentIndex)
        }
        return AXSurface(
            pid: application.pid,
            process: application.name,
            bundleID: application.bundleID,
            nodes: nodes
        )
    }
    return AXSnapshot(surfaces: surfaces)
}

private let phoneLikeExpression = try! NSRegularExpression(pattern: #"\+?\d[\d \u00A0()\-]*\d"#)

func redactIdentity(_ text: String, target: TargetIdentity) -> String {
    var result = text
    let matches = phoneLikeExpression.matches(in: text, range: NSRange(text.startIndex..., in: text))
    for match in matches.reversed() {
        guard let range = Range(match.range, in: result) else { continue }
        if result[range].filter(\.isNumber) == target.digits {
            result.replaceSubrange(range, with: "<authorized-e164>")
        }
    }
    guard let name = target.contactName else { return result }
    return result.replacingOccurrences(of: name, with: "<authorized-contact-name>")
}

func sanitizedAccessibilitySnapshot(target: TargetIdentity) -> [[String: Any]] {
    let keywords = ["accept", "answer", "audio", "call", "facetime", "decline", "voicemail", "communication", "<authorized-e164>", "<authorized-contact-name>"]
    return scanAccessibility().surfaces.flatMap { surface in
        surface.nodes.compactMap { node -> [String: Any]? in
            let redacted = node.texts.map { redactIdentity($0, target: target) }
            let matchingTexts = redacted.filter { text in
                keywords.contains { semanticContains(text, $0) }
            }
            guard !matchingTexts.isEmpty else { return nil }
            return [
                "bundleID": surface.bundleID,
                "process": surface.process,
                "role": node.role,
                "identifier": node.identifier,
                "enabled": node.enabled,
                "texts": matchingTexts,
                "actions": node.actions,
            ]
        }
    }
}

private let accessibilityWakeAttributes = ["AXEnhancedUserInterface", "AXManualAccessibility"]

func unfilteredAccessibilityDump(target: TargetIdentity, wake: Bool) -> [[String: Any]] {
    discoverApplications().map { application -> [String: Any] in
        let root = AXUIElementCreateApplication(application.pid)
        AXUIElementSetMessagingTimeout(root, messagingTimeout)
        var wakeResults: [String: Int] = [:]
        if wake {
            for attribute in accessibilityWakeAttributes {
                wakeResults[attribute] = Int(AXUIElementSetAttributeValue(root, attribute as CFString, kCFBooleanTrue).rawValue)
            }
        }
        let windows = (copyAttribute(root, kAXWindowsAttribute as CFString) as? [AXUIElement])?.count ?? -1
        let nodes = breadthFirstNodes(root: root, children: children) { element, parentIndex in
            readNode(element, parentIndex: parentIndex)
        }
        let rows: [[String: Any]] = nodes.prefix(300).enumerated().map { index, node in
            [
                "i": index,
                "parent": node.parentIndex ?? -1,
                "role": node.role,
                "texts": node.texts.map { redactIdentity($0, target: target) },
                "actions": node.actions.map { $0.split(separator: "\n").first.map(String.init) ?? $0 },
            ]
        }
        return [
            "process": application.name,
            "bundleID": application.bundleID,
            "wake": wakeResults,
            "windows": windows,
            "nodeCount": nodes.count,
            "nodes": rows,
        ]
    }
}
