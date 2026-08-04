<p align="right">
  <a href="README.md">中文</a> · <strong>EN</strong>
</p>

<p align="center">
  <img src=".github/assets/bitbun-product-hero.png" alt="BitBun transfers files, text, and images between two Macs" width="100%">
</p>

<p align="center">
  <strong>Send files, text, and images directly between two Macs.</strong><br>
  <sub>Open BitBun on the same network, choose and approve the device, then drop files or press ⌘V to send clipboard content.</sub><br><br>
  <sub>macOS 14+ Alpha · Local network · No cloud · No account · Windows planned</sub><br><br>
  <a href="https://github.com/anjing-le/anjing-bitbun/releases"><strong>Download for macOS</strong></a>
</p>

<details>
<summary>Build</summary>

Requires Xcode 16+.

```bash
xcodebuild -project BitBun.xcodeproj -scheme BitBun \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
```

</details>

[Architecture](docs/ARCHITECTURE.md) · [Security](SECURITY.md) · [MIT](LICENSE)
