# TNT go：Developer ID 签名与命令行公证流程

本文记录 TNT go 在 **Mac App Store 之外**分发时的 Developer ID 签名、Hardened Runtime、Apple 公证和 Staple 流程。

> 如果“发布到商店”指 Mac App Store，应改用 App Store Connect、App Store 分发证书/描述文件以及 Xcode Organizer 或 Transporter 的上传流程。Developer ID 公证主要用于官网、网盘或其他直接下载渠道，不能替代 Mac App Store 上架流程。

## 1. 适用范围与基本原则

- 公证针对一个具体的构建产物，不要求应用功能已经全部完成。
- 修改源码、资源、`Info.plist`、entitlements 或驱动并重新构建后，必须重新签名、公证和 Staple。
- 已公证的旧版本不会因为后来产生新构建而失效。
- 公证成功后不要再修改 `.app`；任何修改都应重新执行发布流程。
- 私钥、`.p12`、`.p8`、Apple 账户密码和 App 专用密码不得提交到 Git 或发送到聊天中。

## 2. 前置条件

1. 安装 Xcode 及其命令行工具。
2. Apple Developer Program 会员资格有效。
3. 登录钥匙串中存在有效的 `Developer ID Application` 证书及对应私钥。
4. 安装与证书匹配的 Apple 中间证书。当前 Developer ID G2 证书链可使用 Xcode 自带资源：

   ```bash
   security import \
     /Applications/Xcode.app/Contents/SharedFrameworks/DVTFoundation.framework/Versions/A/Resources/DeveloperIDCA-G2.cer \
     -k login.keychain-db -T /usr/bin/codesign
   ```

5. 确认签名身份有效：

   ```bash
   security find-identity -v -p codesigning
   ```

当前项目的签名身份：

```text
Developer ID Application: yifei liang (7UWJ36KL4L)
Team ID: 7UWJ36KL4L
Bundle ID: dev.tntgo.mac
```

## 3. Release 构建与 Developer ID 签名

在项目根目录执行：

```bash
cd /Volumes/ssd0/Users/tzdxf/code/tntgo-mac

export TNTGO_SIGN_IDENTITY='Developer ID Application: yifei liang (7UWJ36KL4L)'
Scripts/build-app.sh release
```

当前 `Scripts/build-app.sh` 会重新创建 App，因此每次重建后都要重新检查签名和 Hardened Runtime。

## 4. 开启 Hardened Runtime

以下命令适用于当前普通构建：

```bash
APP='dist/TNT Go.app'

codesign --force \
  --sign "$TNTGO_SIGN_IDENTITY" \
  --identifier dev.tntgo.mac \
  --options runtime \
  --timestamp \
  "$APP"
```

如果以后使用 `TNTGO_NATIVE_TOUCH=1` 或向主 App 添加其他 entitlements，重签时必须保留对应 entitlements；原生触摸主 App 当前使用 `Experiments/DriverKitTouch/Host/Host.entitlements`。不要直接套用普通构建命令而丢失权限声明。

验证签名和运行时标记：

```bash
codesign --verify --deep --strict --verbose=2 "$APP"
codesign -dv --verbose=4 "$APP" 2>&1 | \
  grep -E 'flags=|Authority=|TeamIdentifier=|Timestamp='
```

预期包括：

```text
flags=0x10000(runtime)
Authority=Developer ID Application: ...
TeamIdentifier=7UWJ36KL4L
```

## 5. 生成公证 ZIP

使用 `ditto` 保留 App 的元数据和签名结构：

```bash
ditto -c -k --keepParent "$APP" dist/TNTGo.zip
```

不要用 Finder 的“压缩”替代此步骤，以免遇到签名资源或元数据问题。

## 6. 配置公证凭据

### 6.1 创建 App 专用密码

打开 <https://account.apple.com/>，在“登录与安全”中创建 App 专用密码。不要使用普通 Apple 账户密码。

### 6.2 保存到钥匙串

```bash
xcrun notarytool store-credentials 'TNTGo-Notary' \
  --apple-id '你的Apple ID' \
  --team-id '7UWJ36KL4L'
```

终端会安全提示输入 App 专用密码，并将其保存到钥匙串描述文件 `TNTGo-Notary`。

也可以使用 App Store Connect API Key（`.p8`、Key ID、Issuer ID）配置 `notarytool`，但密钥仍应保存在本机安全位置，不得入库。

## 7. 提交公证

```bash
xcrun notarytool submit dist/TNTGo.zip \
  --keychain-profile 'TNTGo-Notary' \
  --wait
```

记录输出中的 Submission ID。常见结果：

- `status: Accepted`：公证成功，可以继续 Staple。
- `status: Invalid`：公证失败，必须查看日志并修复后重新打包提交。

查询状态：

```bash
xcrun notarytool history --keychain-profile 'TNTGo-Notary'
```

查看失败日志：

```bash
xcrun notarytool log 'SUBMISSION_ID' \
  --keychain-profile 'TNTGo-Notary'
```

重点检查嵌套二进制、驱动、Hardened Runtime、时间戳、Bundle ID 和 Developer ID 签名。不要仅为消除错误而绕过驱动签名要求或删除必要功能。

## 8. Staple 与最终打包

公证成功后，将票据附加到 App：

```bash
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
```

Staple 后重新生成最终分发 ZIP：

```bash
ditto -c -k --keepParent "$APP" dist/TNTGo-notarized.zip
```

ZIP 是在 Staple 之前生成的公证提交包；最终发布应使用这里重新生成的 `TNTGo-notarized.zip`。

## 9. 分发前验证

```bash
codesign --verify --deep --strict --verbose=2 "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute --verbose=4 "$APP"
```

应尽可能在一台保持 Gatekeeper 默认设置、未安装开发环境的 Mac 上验证下载、解压和首次启动。

当前开发机的 `spctl` 曾显示 `override=security disabled`，因此本机显示 `accepted` 不能单独证明其他用户的 Mac 可以正常通过 Gatekeeper。

## 10. 每次发布的检查清单

- [ ] 完成功能修改和测试。
- [ ] 更新版本号与构建号。
- [ ] 执行 Release 构建。
- [ ] 使用 Developer ID Application 签名。
- [ ] 确认 Hardened Runtime 和所需 entitlements。
- [ ] 验证嵌套驱动、Dext 和其他可执行内容。
- [ ] 使用 `ditto` 生成新的公证 ZIP。
- [ ] 提交公证并获得 `Accepted`。
- [ ] 对 App 执行 Staple 和验证。
- [ ] Staple 后重新生成最终分发 ZIP。
- [ ] 在保持默认安全设置的 Mac 上测试。
- [ ] 归档最终产物及对应源码版本。

## 当前进度（2026-11-29）

- Developer ID 证书及私钥可用。
- Developer ID G2 中间证书已安装。
- 当前 `dist/TNT Go.app` 已使用 Developer ID 签名并开启 Hardened Runtime。
- `dist/TNTGo.zip` 已生成，可用于提交公证。
- 尚未配置 `TNTGo-Notary` 凭据，尚未提交公证或执行 Staple。
