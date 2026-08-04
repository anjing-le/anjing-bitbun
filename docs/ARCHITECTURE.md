# Architecture

BitBun is one product with separate native clients and one shared protocol contract.

## Status

| Component | Status |
| --- | --- |
| macOS client | Alpha |
| Windows client | Planned — not implemented |
| Cross-platform protocol | Design stage |
| macOS ↔ Windows transfers | Not available |

## Target layout

```text
apps/
├── macos/                 SwiftUI + AppKit
└── windows/               C# + WinUI 3
protocol/
├── spec/                  versioned wire protocol
├── schemas/               machine-readable messages
└── fixtures/              shared compatibility vectors
integration/
└── cross-platform/        macOS ↔ Windows tests
docs/
```

The existing macOS source stays in its current location while the alpha is being stabilized. It moves into `apps/macos/` when the transport boundary is extracted; an empty Windows shell is not useful before that point.

## Boundaries

Each native client owns its UI, lifecycle, permissions, credential storage, filesystem integration, and packaging. The shared contract owns discovery semantics, pairing, capabilities, message envelopes, transfer metadata, acknowledgements, cancellation, errors, and compatibility fixtures.

Platform frameworks never become wire-protocol concepts.

## Transport direction

The macOS alpha currently uses Apple MultipeerConnectivity and therefore supports Mac-to-Mac communication only. The cross-platform transport will use DNS-SD for discovery and TLS over TCP for authenticated connections. DNS-SD discovers a device; it never proves identity.

The internal identifiers `anjing-link` and `anjing-resource-v1.` intentionally remain stable so BitBun can communicate with earlier alpha builds. They are protocol IDs, not product branding.

The protocol will start with a small versioned vocabulary:

```text
hello
pair.request / pair.confirm
transfer.offer / accept / reject
chunk / complete
ack / cancel / error / ping
```

Control messages are bounded and versioned. File bytes remain binary rather than Base64. A completed transfer is verified by size and digest before it becomes visible to the receiver.

## Delivery order

1. Stabilize and test the macOS alpha on real Macs.
2. Extract `TransferEngine`, `WireProtocol`, and `PeerTransport` boundaries.
3. Publish protocol fixtures and compatibility tests.
4. Move macOS to Network.framework behind the new transport boundary.
5. Build the native WinUI 3 client against the same contract.
6. Gate releases on macOS ↔ Windows integration tests.

A shared Rust core is deliberately deferred. Swift and C# should first share the specification, fixtures, and state-machine tests; native UI remains native on both platforms.
