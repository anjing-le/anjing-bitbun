<p align="right">
  <strong>中文</strong> · <a href="README_EN.md">EN</a>
</p>

<p align="center">
  <img src=".github/assets/bitbun-product-hero.png" alt="BitBun：在两台 Mac 之间传输文件、文字和图片" width="100%">
</p>

<p align="center">
  <strong>两台 Mac 之间，直接传文件、文字和图片。</strong><br>
  <sub>在同一网络打开 BitBun，选择并确认设备；拖入文件，或按 ⌘V 发送剪贴板内容。</sub><br><br>
  <sub>macOS 14+ Alpha · 本地网络 · 无云端 · 无账户 · Windows 规划中</sub><br><br>
  <a href="https://github.com/anjing-le/anjing-bitbun/releases"><strong>下载 macOS</strong></a>
</p>

<details>
<summary>开发构建</summary>

需要 Xcode 16+。

```bash
xcodebuild -project BitBun.xcodeproj -scheme BitBun \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
```

</details>

[架构](docs/ARCHITECTURE.md) · [安全](SECURITY.md) · [MIT](LICENSE)
