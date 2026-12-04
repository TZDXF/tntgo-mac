# GitHub Release 与 Apple 公证

推送与 App 版本一致的标签（例如 `v0.1.0`）会触发发布。GitHub Actions 在专用 Apple 芯片 Mac 上测试、构建并签名，再向 Apple 提交 App 公证。脚本为 App 附加公证票据后，将它打包到带有「应用程序」快捷方式的 DMG 并对 DMG 签名、公证和附票。Sparkle 为自动更新用的 ZIP 和更新清单签名。GitHub Actions 将 DMG、ZIP 和 `appcast.xml` 一并发布到 GitHub Releases，并标记为 Latest。

## 本机发布环境

GitHub Actions 将发布任务交给带有 `tntgo-release` 标签的本机 ARM64 runner。发布期间请保持 Mac 开机联网，runner 用户已登录且能访问签名钥匙串。使用 Xcode 中的 Swift 6.4 和 DriverKit SDK。

仓库的 `release` environment 提供四个变量：`TNTGO_SIGN_IDENTITY` 为 Developer ID Application 身份，`TNTGO_APP_PROFILE` 和 `TNTGO_DEXT_PROFILE` 为分发描述文件的本机绝对路径，`TNTGO_DISPLAY_UUID` 为 TNT go 显示器 UUID。公证使用本机钥匙串配置 `tntgo-mac`，Sparkle 使用钥匙串账号 `dev.tntgo.mac`。仅批准可信代码在这台持有发布凭据的 Mac 上运行。

## 发布

更新 `Scripts/build-app.sh` 中的 VERSION，提交代码后从该提交推送对应标签。以下示例使用 0.1.0。

```sh
git tag v0.1.0
git push origin v0.1.0
```

在 Actions 中查看 **Notarize and publish macOS release**。公证拒绝时脚本会查询 Apple 的提交日志。修复签名或描述文件后再发布。发布后建议在开启默认 Gatekeeper 和 SIP 的 Mac 上测试首次启动、驱动激活及实际升级。

## 本地公证

在本机钥匙串配置好签名身份及 tntgo-mac 公证凭据后，导出 TNTGO_SIGN_IDENTITY、TNTGO_APP_PROFILE 和 TNTGO_DEXT_PROFILE，并设置 `DISPLAY_UUID` 为目标显示器 UUID。依次运行：

```sh
Scripts/build-app.sh release
Scripts/notarize-release.sh
Scripts/package-update.sh
```

最终的 DMG、ZIP 和 `appcast.xml` 位于 `dist/releases/v版本号/`。钥匙串公证配置使用其他名称时，可设置 `TNTGO_NOTARY_PROFILE`。

[Apple 公证文档](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) · [DriverKit 分发权限](https://developer.apple.com/contact/request/system-extension/)
