# ADR-0018: A configured contact name is an optional caller identity

Status: Accepted

## Decision

macOS renders a saved contact's name, not digits, on FaceTime call banners and Click to Call prompts. When `FACETIME_BRIDGE_AUTHORIZED_CALLER_CONTACT_NAME` is set, call-card text whose visible content is exactly that name, alone or followed by a comma, identifies the authorized caller in addition to the E.164 identity. Bidi isolation controls are ignored. Case, spelling, and word boundaries must match exactly; suggested names, longer names, and names inside other text never authorize.

The name must start with a letter and contain only letters, `.`, `'`, `-`, and single spaces, at most 64 characters. Digits, commas, `@`, and surrounding whitespace fail closed.

macOS resolves the displayed name from the verified caller handle through the local Contacts store. A contact name is therefore only as trustworthy as write access to that store. Deployments that set the variable must ensure nothing running as the bridge user can edit Contacts, and must keep exactly one contact with that name.

Without the variable, behavior is unchanged and contact labels never authorize.

## Enforcement

Native authorization fixtures prove exact-name banners and prompts authorize their own card action, and that unset names, case changes, longer names, suggested names, embedded names, other cards' actions, and invalid configured names fail closed. Snapshots redact the configured name.
