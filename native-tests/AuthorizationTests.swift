import AppKit
import ApplicationServices
import Foundation

private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
        exit(1)
    }
}

private func node(
    role: String = "AXGenericElement",
    title: String = "",
    description: String = "",
    value: String = "",
    help: String = "",
    identifier: String = "",
    enabled: Bool = true,
    actions: [String] = [],
    parentIndex: Int? = nil
) -> AXNode {
    AXNode(
        element: AXUIElementCreateSystemWide(),
        role: role,
        identifier: identifier,
        title: title,
        description: description,
        value: value,
        help: help,
        enabled: enabled,
        actions: actions,
        parentIndex: parentIndex
    )
}

private func surface(_ nodes: [AXNode]) -> AXSurface {
    AXSurface(pid: 1, process: "NotificationCenter", bundleID: "com.apple.notificationcenterui", nodes: nodes)
}

@main
struct AuthorizationTests {
    static func main() throws {
        let target = try TargetIdentity(handle: "+15550101001")
        let other = try TargetIdentity(handle: "+15550101002")
        let minimum = try TargetIdentity(handle: "+12345678")

        require(identifiesTarget(target.handle, target: target), "exact E.164 identity must authorize")
        require(identifiesTarget("+1 (555) 010-1001", target: target), "full digit-normalized identity must authorize")
        require(!identifiesTarget("(555) 010-1001", target: target), "national suffix must not authorize")
        require(!identifiesTarget("Untrusted Display Label", target: target), "display text must not authorize")
        require(!identifiesTarget(other.handle, target: target), "different E.164 identity must not authorize")
        require(
            !identifiesTarget("attacker+15550101001@example.invalid", target: target),
            "an email containing the authorized digits must not authorize"
        )
        require(identifiesTarget(minimum.handle, target: minimum), "minimum-length valid E.164 identity must authorize")

        for invalid in ["", " +15550101001", "+15550101001\n", "+١٥٥٥٠١٠١٠٠١", "+05550101001", "+1234567", "+1234567890123456", "not-a-phone"] {
            do {
                _ = try TargetIdentity(handle: invalid)
                require(false, "invalid E.164 identity must be rejected")
            } catch ArgumentError.invalidTarget {
            }
        }

        let exactCall = node(
            role: kAXButtonRole as String,
            title: "Call",
            description: "Click to Call",
            value: target.handle,
            help: "Untrusted Display Label",
            actions: [kAXPressAction as String]
        )
        let cardIdentity = node(value: "+1 (555) 010-1001", parentIndex: 0)
        let cardCall = node(
            role: kAXButtonRole as String,
            title: "Call",
            description: "Click to Call",
            actions: [kAXPressAction as String],
            parentIndex: 0
        )
        let unrelatedCall = node(
            role: kAXButtonRole as String,
            title: "Call",
            description: "Click to Call",
            actions: [kAXPressAction as String],
            parentIndex: 1
        )
        let wrongHandleCall = node(
            role: kAXButtonRole as String,
            title: "Call",
            description: "Click to Call",
            value: other.handle,
            help: "Untrusted Display Label",
            actions: [kAXPressAction as String]
        )

        require(
            outgoingCandidates(in: AXSnapshot(surfaces: [surface([exactCall])]), target: target).count == 1,
            "exact E.164 identity on the action must authorize"
        )
        require(
            outgoingCandidates(in: AXSnapshot(surfaces: [surface([cardIdentity, cardCall])]), target: target).count == 1,
            "exact identity and action on one card must authorize"
        )
        require(
            outgoingCandidates(in: AXSnapshot(surfaces: [surface([cardIdentity, unrelatedCall])]), target: target).isEmpty,
            "identity on one card must not authorize another card's action"
        )
        require(
            outgoingCandidates(in: AXSnapshot(surfaces: [surface([wrongHandleCall])]), target: target).isEmpty,
            "display text with a different E.164 identity must not authorize"
        )
        require(
            outgoingCandidates(in: AXSnapshot(surfaces: [surface([exactCall, exactCall])]), target: target).count == 2,
            "ambiguous exact actions must remain visible to the caller and fail closed"
        )

        let connected = node(
            title: "FaceTime Audio",
            description: target.handle,
            value: "Untrusted Display Label",
            help: "Connected"
        )
        let wrongConnected = node(
            title: "FaceTime Audio",
            description: other.handle,
            value: "Untrusted Display Label",
            help: "Connected"
        )
        require(state(of: surface([connected]), target: target).state == .connected, "exact E.164 identity must authorize connected state")
        require(state(of: surface([wrongConnected]), target: target).state == .unknown, "display text must not authorize state")
        let disconnected = node(title: "FaceTime Audio", description: target.handle, help: "Disconnected")
        require(state(of: surface([disconnected]), target: target).state == .ended, "Disconnected must not match Connected")
        let timedConnected = node(title: "FaceTime Audio", description: target.handle, help: "0:12")
        require(state(of: surface([timedConnected]), target: target).state == .connected, "a live timer must classify connected")
        let timedEnded = node(title: "FaceTime Audio", description: target.handle, help: "Call Ended 0:12")
        require(state(of: surface([timedEnded]), target: target).state == .ended, "a timed ended summary must not classify connected")

        let named = try TargetIdentity(handle: "+15550101001", contactName: "Avery Quinn")
        require(identifiesTarget("Avery Quinn", target: named), "the exact configured contact name must authorize")
        require(identifiesTarget("\u{202A}Avery Quinn\u{202C}, FaceTime Audio", target: named), "a bidi-isolated contact name banner must authorize")
        require(identifiesTarget("\u{2068}Avery Quinn\u{2069}, Click to Call", target: named), "a contact name call prompt must authorize")
        require(identifiesTarget(named.handle, target: named), "a named target must still authorize its E.164 identity")
        require(!identifiesTarget("Avery Quinn, FaceTime Audio", target: target), "a contact name must not authorize when none is configured")
        require(!identifiesTarget("avery quinn, FaceTime Audio", target: named), "a contact name must match case exactly")
        require(!identifiesTarget("Avery Quinnn, FaceTime Audio", target: named), "a longer name must not authorize")
        require(!identifiesTarget("Avery Quinn Smith, FaceTime Audio", target: named), "a name extending the configured name must not authorize")
        require(!identifiesTarget("Maybe: Avery Quinn, FaceTime Audio", target: named), "a suggested name must not authorize")
        require(!identifiesTarget("Call from Avery Quinn", target: named), "a name inside other text must not authorize")

        for invalidName in ["", " Avery", "Avery ", "Avery  Quinn", "Avery1", "Avery, Quinn", "avery@example.invalid", "+15550101001", String(repeating: "A", count: 65)] {
            do {
                _ = try TargetIdentity(handle: "+15550101001", contactName: invalidName)
                require(false, "invalid contact name \(invalidName.debugDescription) must be rejected")
            } catch ArgumentError.invalidContactName {
            }
        }

        let namedBannerCard = node(
            description: "\u{2068}Avery Quinn\u{2069}, FaceTime Audio",
            actions: [kAXPressAction as String],
            parentIndex: 0
        )
        let namedAnswer = node(role: kAXButtonRole as String, description: "Answer", actions: [kAXPressAction as String], parentIndex: 0)
        let strayAnswer = node(role: kAXButtonRole as String, description: "Answer", actions: [kAXPressAction as String], parentIndex: 1)
        require(
            authorizedIncomingNodes(on: surface([namedBannerCard, namedAnswer]), target: named).count == 1,
            "a contact name banner must authorize its own Answer action"
        )
        require(
            authorizedIncomingNodes(on: surface([namedBannerCard, namedAnswer]), target: target).isEmpty,
            "a contact name banner must not authorize without a configured name"
        )
        require(
            authorizedIncomingNodes(on: surface([namedBannerCard, strayAnswer]), target: named).isEmpty,
            "a contact name banner must not authorize another card's Answer action"
        )

        let namedPrompt = node(description: "\u{2068}Avery Quinn\u{2069}, Click to Call", parentIndex: 0)
        let namedPromptCall = node(
            role: kAXButtonRole as String,
            title: "Call",
            description: "Click to Call",
            actions: [kAXPressAction as String],
            parentIndex: 0
        )
        require(
            outgoingCandidates(in: AXSnapshot(surfaces: [surface([namedPrompt, namedPromptCall])]), target: named).count == 1,
            "a contact name call prompt must authorize its own Call action"
        )
        require(
            outgoingCandidates(in: AXSnapshot(surfaces: [surface([namedPrompt, namedPromptCall])]), target: target).isEmpty,
            "a contact name call prompt must not authorize without a configured name"
        )

        let extensionPath = "/System/Library/ExtensionKit/Extensions/FaceTimeNotificationExtension.appex/Contents/MacOS/FaceTimeNotificationExtension"
        let viewBridgePath = "/System/Library/PrivateFrameworks/FaceTimeNotificationViewBridge.framework/Versions/A/XPCServices/FaceTimeNotificationViewBridgeService.xpc/Contents/MacOS/FaceTimeNotificationViewBridgeService"
        let notificationServicePath = "/System/Library/PrivateFrameworks/FaceTimeNotification.framework/Versions/A/XPCServices/FaceTimeNotificationService.xpc/Contents/MacOS/FaceTimeNotificationService"
        let records = [
            ProcessRecord(pid: 10, uid: 502, executablePath: extensionPath),
            ProcessRecord(pid: 11, uid: 502, executablePath: viewBridgePath),
            ProcessRecord(pid: 12, uid: 502, executablePath: notificationServicePath),
            ProcessRecord(pid: 13, uid: 501, executablePath: extensionPath),
            ProcessRecord(pid: 14, uid: 502, executablePath: "/usr/bin/unrelated"),
            ProcessRecord(pid: 15, uid: 502, executablePath: "/Applications/Renamed.app/Contents/MacOS/Renamed"),
            ProcessRecord(pid: 10, uid: 502, executablePath: extensionPath),
            ProcessRecord(pid: 0, uid: 502, executablePath: extensionPath),
        ]
        let discovered = callSurfaceProcesses(records, currentUID: 502) { record in
            record.pid == 15 ? "com.apple.FaceTime" : ""
        }
        require(discovered.map(\.pid) == [10, 11, 12, 15], "discovery must include the macOS 26 call banner hosts and known bundles for this user only, once each")
        require(discovered.first?.name == "FaceTimeNotificationExtension", "discovery must name a process by its executable")
        require(discovered.last?.bundleID == "com.apple.FaceTime", "discovery must carry the resolved bundle identifier")

        require(
            redactIdentity("FaceTime, +1 (555) 010-1001, Missed FaceTime Audio Call", target: named)
                == "FaceTime, <authorized-e164>, Missed FaceTime Audio Call",
            "a formatted authorized number must be redacted"
        )
        require(redactIdentity("Avery Quinn, FaceTime Audio", target: named) == "<authorized-contact-name>, FaceTime Audio", "the configured contact name must be redacted")
        require(redactIdentity("+1 (555) 010-1002, FaceTime Audio", target: named) == "+1 (555) 010-1002, FaceTime Audio", "a different number must be left intact")
        require(redactIdentity("+15550101001 and 15550101001", target: target) == "<authorized-e164> and <authorized-e164>", "compact authorized numbers must be redacted")

        var treeChildren: [Int: [Int]] = [0: Array(1...500) + [9000]]
        var treeNodes: [Int: AXNode] = [0: node(role: "AXApplication", title: "NotificationCenter")]
        for widget in 1...500 {
            treeChildren[widget] = [widget + 1000]
            treeNodes[widget] = node(role: "AXGroup", title: "Widget")
            treeNodes[widget + 1000] = node(role: "AXStaticText", value: "Sunny")
        }
        treeChildren[9000] = [9001]
        treeNodes[9000] = node(role: "AXGroup", identifier: "FACETIME_NOTIFICATION")
        treeChildren[9001] = [9002, 9003, 9004]
        treeNodes[9001] = node(role: "AXGroup")
        treeNodes[9002] = node(description: "\u{2068}Avery Quinn\u{2069}, FaceTime Audio")
        treeNodes[9003] = node(role: kAXButtonRole as String, description: "Accept", actions: [kAXPressAction as String])
        treeNodes[9004] = node(role: kAXButtonRole as String, description: "Decline", actions: [kAXPressAction as String])
        let crowded = breadthFirstNodes(root: 0, children: { treeChildren[$0] ?? [] }) { element, parentIndex in
            let template = treeNodes[element]!
            return AXNode(element: template.element, role: template.role, identifier: template.identifier, title: template.title,
                          description: template.description, value: template.value, help: template.help,
                          enabled: template.enabled, actions: template.actions, parentIndex: parentIndex)
        }
        require(crowded.contains { $0.description == "Accept" }, "a call card behind a crowded widget tree must still be scanned")
        require(crowded.contains { $0.description.contains("Avery Quinn") }, "the call card identity behind a crowded widget tree must be scanned")
        require(crowded.count <= 1_201, "a crowded tree must stay inside the general and call budgets")
        let crowdedSurface = AXSurface(pid: 1, process: "NotificationCenter", bundleID: "com.apple.notificationcenterui", nodes: crowded)
        require(
            authorizedIncomingNodes(on: crowdedSurface, target: named).map(\.description) == ["Accept"],
            "an Accept button on the authorized ring card must be the answer action"
        )
        require(authorizedIncomingNodes(on: crowdedSurface, target: target).isEmpty, "the crowded ring card must not authorize without its identity")
        require(state(of: crowdedSurface, target: named).state == .ringing, "the crowded ring card must classify ringing")

        var floodChildren: [Int: [Int]] = [0: [1]]
        var floodNodes: [Int: AXNode] = [0: node(role: "AXApplication"), 1: node(role: "AXGroup", identifier: "FACETIME_NOTIFICATION")]
        floodChildren[1] = Array(2...3000)
        for element in 2...3000 { floodNodes[element] = node(role: "AXStaticText", value: "noise") }
        let flooded = breadthFirstNodes(root: 0, children: { floodChildren[$0] ?? [] }) { element, parentIndex in
            let template = floodNodes[element]!
            return AXNode(element: template.element, role: template.role, identifier: template.identifier, title: template.title,
                          description: template.description, value: template.value, help: template.help,
                          enabled: template.enabled, actions: template.actions, parentIndex: parentIndex)
        }
        require(flooded.count <= 1_201, "a call subtree must not scan without bound")

        let menuChildren: [Int: [Int]] = [0: [1], 1: [2]]
        let menuNodes: [Int: AXNode] = [0: node(role: "AXApplication"), 1: node(role: kAXMenuBarRole as String), 2: node(role: "AXMenuItem")]
        let pruned = breadthFirstNodes(root: 0, children: { menuChildren[$0] ?? [] }) { element, parentIndex in
            let template = menuNodes[element]!
            return AXNode(element: template.element, role: template.role, identifier: template.identifier, title: template.title,
                          description: template.description, value: template.value, help: template.help,
                          enabled: template.enabled, actions: template.actions, parentIndex: parentIndex)
        }
        require(pruned.count == 2, "menu bars must still be pruned")

        let recents = AXSurface(pid: 30, process: "Phone", bundleID: "com.apple.mobilephone", nodes: [
            node(role: "AXStaticText", value: "\u{202A}Avery Quinn\u{202C}, FaceTime Audio"),
            node(role: "AXStaticText", value: "3:48\u{202F}pm"),
            node(role: "AXStaticText", value: "FaceTime Audio"),
        ])
        require(state(of: recents, target: named).state != .connected, "a Phone Recents row with a time of day must not read as a connected call")
        let ringCard = surface([namedBannerCard, namedAnswer])
        require(
            state(of: AXSnapshot(surfaces: [recents, ringCard]), target: named).state == .ringing,
            "an open Phone Recents window must not mask an authorized ring"
        )
        let inCall = AXSurface(pid: 31, process: "Phone", bundleID: "com.apple.mobilephone", nodes: [
            node(role: kAXButtonRole as String, description: "communication audio"),
        ])
        require(state(of: inCall, target: named).state == .connected, "the Phone in-call surface must still read as connected")

        require(identityDigitFixturePasses(), "identity digit fixtures must pass")
        require(faceTimeIncomingFixturePasses(), "incoming banner containment fixtures must pass")
        require(authorityLifecyclePasses(), "call authority lifecycle fixtures must pass")

        var cache = BundleIdentifierCache()
        var resolved: [pid_t] = []
        func lookUp(_ records: [ProcessRecord], as identifier: String) -> [pid_t: String] {
            cache.identifiers(for: records) { resolved.append($0.pid); return identifier }
        }
        let editor = ProcessRecord(pid: 40, uid: 501, executablePath: "/Applications/Editor.app/Contents/MacOS/Editor")
        let tool = ProcessRecord(pid: 41, uid: 501, executablePath: "/usr/bin/tool")
        let center = ProcessRecord(pid: 42, uid: 501, executablePath: "/System/NotificationCenter")
        _ = lookUp([editor], as: "example.editor")
        _ = lookUp([tool, editor], as: "")
        require(lookUp([tool, editor], as: "wrong")[40] == "example.editor", "a running process must keep its resolved identity")
        require(resolved == [40, 41], "a running process must be resolved only once")
        _ = lookUp([center], as: "")
        require(
            lookUp([center], as: "com.apple.notificationcenterui")[42] == "com.apple.notificationcenterui",
            "a call surface seen before it has an identity must be resolved again"
        )
        let replaced = ProcessRecord(pid: 42, uid: 501, executablePath: "/Applications/Other.app/Contents/MacOS/Other")
        require(lookUp([replaced], as: "example.other")[42] == "example.other", "a reused pid must not keep the old identity")

        func evidence(_ state: CallState, authorized: Bool = false) -> StateEvidence {
            StateEvidence(state: state, duration: nil, surface: nil, authorized: authorized)
        }
        func reads(_ sequence: [StateEvidence], until done: (StateEvidence) -> Bool) -> (reads: Int, pauses: Int) {
            var reads = 0
            var pauses = 0
            _ = pollState(until: done, read: { reads += 1; return sequence[reads - 1] }, pause: { pauses += 1 })
            return (reads, pauses)
        }
        let ring = reads(
            [evidence(.idle), evidence(.unknown), evidence(.ringing), evidence(.connected, authorized: true), evidence(.ringing, authorized: true)],
            until: isAuthorizedRing
        )
        require(ring.reads == 5, "waiting for a ring must return only for an authorized ring")
        require(ring.pauses == 4, "waiting for a ring must pause after every scan that finds none")
        let end = reads([evidence(.connected), evidence(.connected, authorized: true), evidence(.idle)], until: isCallOver)
        require(end.reads == 3, "waiting for the end must hold while any call is connected")
        require(ControlCommand(rawValue: "wait-ring") == .waitRing, "wait-ring must be a helper command")
        require(ControlCommand(rawValue: "wait-end") == .waitEnd, "wait-end must be a helper command")

        let hangup = hangupTarget(target)
        require(!hangup.ok && hangup.errorCode == "NO_AUTHORIZED_CALL", "hangup without live call authority must refuse")

        print("native authorization regressions passed")
    }
}
