# TNT go 应用图标

石墨黑圆角底板上的红色锤子采用 Smartisan/TNT 原版「T 字锤」轮廓：左方右尖的锤头、细长锤柄与斜切柄尾。锤子保持 32° 斜置，白苹果倾斜 25°，右侧重绘为完整、连续饱满的苹果外轮廓，锤头位置保持不变。

- `AppIcon.svg`：1024 × 1024 矢量源文件。
- `AppIcon.png`：由矢量源渲染的 1024 × 1024 位图。
- `AppIcon.icns`：包含 16–512 pt 及对应 2× 尺寸的 macOS 图标。

修改 SVG 后，将其重新渲染为同尺寸 PNG，再运行 `Scripts/build-icon.sh` 更新 ICNS。`Scripts/build-app.sh` 会把 ICNS 复制进 App，并设置 `CFBundleIconFile`。
