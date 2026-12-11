# GitHub Release 与开发者版发布

推送与 App 版本一致的标签（例如 `v0.2.0`）会触发发布。GitHub Actions 在专用 Apple 芯片 Mac 上测试并构建开发者版，再用 `Scripts/make-dmg.sh` 生成安装 DMG。自动化环境无法可靠继承 Finder 自动化授权，因此 CI 会设置 `TNTGO_SKIP_DMG_LAYOUT=1` 生成无界面排版但仍可直接拖入「应用程序」的镜像；本机手动打包时可以保留带背景和固定图标位置的 Finder 排版。Sparkle 为自动更新用的 ZIP 和更新清单签名。GitHub Actions 将 DMG、ZIP 和 `appcast.xml` 一并发布到 GitHub Releases，并标记为 Latest。

当前流程**不调用 Apple 公证，也不要求 Developer ID 证书**。App 使用发布机可用的本机自签名身份；没有固定身份时退回 ad-hoc 签名。因为系统无法验证开发者身份，首次启动可能被 Gatekeeper 拦截，用户需要右键 App 选择「打开」，或在「系统设置 → 隐私与安全性」中手动放行。

## 本机发布环境

GitHub Actions 将发布任务交给带有 `tntgo-release` 标签的本机 ARM64 runner。发布期间请保持 Mac 开机联网，runner 用户已登录。使用 Xcode 中的 Swift 6.4 和 DriverKit SDK。仓库的 `release` environment 只需配置 `TNTGO_DISPLAY_UUID` 为 TNT go 显示器 UUID；不再读取 Developer ID 身份和分发描述文件。

生成更新使用发布机钥匙串中账号为 `dev.tntgo.mac` 的 Sparkle Ed25519 密钥。迁移发布机时须安全迁移同一密钥，以便已安装的客户端继续验证新版。

## 发布

更新 `Scripts/build-app.sh` 中的 `VERSION`，提交代码后从该提交推送对应标签。以下示例使用 0.2.0。

```sh
git tag v0.2.0
git push origin v0.2.0
```

在 Actions 中查看 **Build and publish macOS developer release**。流程会测试、构建、生成 DMG、签名 Sparkle 更新并发布 GitHub Release，不会提交 Apple 公证。

## 本地打包

不设置 Developer ID 相关环境变量，依次运行：

```sh
unset TNTGO_SIGN_IDENTITY TNTGO_APP_PROFILE TNTGO_DEXT_PROFILE
Scripts/build-app.sh release
Scripts/make-dmg.sh
Scripts/package-update.sh
```

DMG 布局通过 Finder 的 AppleScript 自动化写入，运行发布的用户需要允许终端（或 runner）控制「访达」。无图形会话或不方便授权时，设置 `TNTGO_SKIP_DMG_LAYOUT=1` 可跳过窗口布局，只生成未排版的镜像。也可单独运行 `Scripts/make-dmg.sh [app] [输出.dmg]` 预览安装界面。

最终的 DMG、ZIP 和 `appcast.xml` 位于 `dist/releases/v版本号/`。

## 可选：恢复 Apple 公证

如果以后恢复 Apple Developer Program，配置 `TNTGO_SIGN_IDENTITY`、`TNTGO_APP_PROFILE`、`TNTGO_DEXT_PROFILE` 后，可继续使用 `Scripts/notarize-release.sh` 对 App 和 DMG 签名、公证并附票。当前自动化发布流程不调用该脚本。

[Apple 公证文档](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) · [DriverKit 分发权限](https://developer.apple.com/contact/request/system-extension/)
