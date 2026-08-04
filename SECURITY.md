# Security

BitBun is alpha software. Use it only on networks and devices you trust.

- Sessions require MultipeerConnectivity encryption.
- Every incoming invitation requires an explicit decision.
- Incoming files use a temporary name and never overwrite an existing file.
- Received files are never opened or executed automatically.
- Clipboard content is read only after an explicit `⌘V`; the receiver's clipboard is never changed automatically.
- There is no cloud relay, account, analytics, or remote-command channel.

The current alpha does not yet provide durable device-key pinning. A public stable release must add persistent device identities and a verified pairing handshake before claiming persistent trust.

Please report vulnerabilities privately to the repository owner instead of opening a public issue.
