# TileShift

[English](README.md) · [下载 v0.4.0](https://github.com/tREeFrOGcoder/TileShift/releases/tag/v0.4.0) · [观看 21 秒演示](https://github.com/tREeFrOGcoder/TileShift/releases/download/v0.4.0/TileShift-Demo.mp4)

选一个照片文件夹，把它变成 macOS 屏幕保护程序。横图和竖图会自动排成大幅拼图，每次平滑换一行。TileShift 默认直接读取原图，包含子文件夹。预览满意后应用一次，就可以退出管理应用，由 macOS 启动屏保。

![TileShift 内置风景演示与播放设置](https://raw.githubusercontent.com/tREeFrOGcoder/TileShift/v0.4.0/docs/studio-zh.png)

## 开始使用

编译目标为 macOS 14 及以上。应用和屏保均包含 Apple 芯片与 Intel 两种架构，目前在 Apple 芯片上做过运行测试。不同系统版本对第三方屏保的支持和设置入口可能有所不同。

**推荐本机编译安装**。准备好较新的 Xcode 开发工具、Python 3 和已登录的 macOS 桌面。

~~~sh
git clone https://github.com/tREeFrOGcoder/TileShift.git
cd TileShift
make -j3 install
open ~/Applications/TileShift.app
~~~

只想预览，可以把最后两行换成 `make preview`。[发布页](https://github.com/tREeFrOGcoder/TileShift/releases/tag/v0.4.0)另有内嵌屏保插件的双架构应用包。该包使用本地 ad hoc 签名，未做 Developer ID 签名或 Apple 公证，[macOS 可能会阻止打开下载的应用](https://support.apple.com/zh-cn/102445)。

1. 点「选择照片文件夹」或「选文件夹」，默认直接引用原图。「创建独立快照」默认不勾选。请确认子目录中的照片也适合在屏保展示。
2. 日常可以用「均衡」，希望滑动时保留更多细节可选「清晰」。调好停留时间、滑动时长和间距，点「应用到屏保」。
3. 使用独立应用包时，可点「安装屏保」安装插件。首次使用在[系统设置](https://support.apple.com/zh-cn/guide/mac-help/mchl4b68853d/mac)中选中 TileShift。请将屏保启动时间设在关闭显示器之前。
4. 现在可以关掉应用，无需添加登录项。以后在「我的图集」中切换文件夹，再点「应用到屏保」，下次启动屏保时生效。

**公开演示**每次启动都只显示由项目代码绘制的 14 张风景插画。空格暂停，→ 换一组，⌘F 全屏，Esc 退出。⌘D 会在演示和私人图集间切换，可能立即显示私人照片。系统空闲屏保仍会展示已应用的照片。

## 照片如何存放

| 方式 | 下次启动屏保时 | 存储开销 |
|---|---|---|
| **引用文件夹**，默认选中 | 重新扫描原目录和子目录，自动反映增删 | 只保存路径和目录身份等信息 |
| **独立快照**，手动勾选 | 保留导入时的内容，可在访达中单独维护 | 优先使用 APFS 克隆，无法克隆时完整复制 |

扫描时跳过隐藏项、符号链接和软件包内部。可读取 ImageIO 支持的 JPEG、HEIC、PNG 等格式。移动或替换根文件夹后请重新选择。

管理应用和系统屏保进程的[文件访问权限可能不同](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox)。如果能预览却无法在屏保中看到照片，请确认磁盘已连接。如果系统提供「屏保选项」，可点「授权文件夹」再次选择同一个目录。仍受限时，可选「图片」中的目录，或手动创建独立快照。TileShift 不会因为访问失败而自动复制照片。

配置保存在 `~/Pictures/.TileShift`。当前播放配置只记录图集标识和选项。`links` 保存引用路径和身份信息，`sets` 保存独立快照。可选的只读授权书签保存在屏保宿主的偏好设置中。旧版已应用的 `~/Pictures/TileShift` 仍然有效。新安装的应用需要用户主动选择照片来源。

「移除」引用只会忘记该目录，原文件保留。移除独立快照会将副本及其后续添加的文件一起移到废纸篓。要移除当前图集，请先切换并应用其他图集。快照保留原文件内的拍摄和位置信息。TileShift 不上传照片，也不收集使用数据。云盘服务可能自行下载或同步照片。

## 为什么按格子尺寸解码

一张 6224 × 4672 的原图按每像素 4 字节展开，未计行对齐约需 **111 MiB**。屏幕上的单个格子通常只需要其中一部分像素。TileShift 根据 EXIF 方向、照片比例、格子大小和显示器缩放倍率计算 ImageIO 解码尺寸。每个宿主进程最多同时执行两项解码，并在滑动前预取新照片。

[查看同一处羽毛细节的两种解码结果](https://github.com/tREeFrOGcoder/TileShift/releases/download/v0.4.0/TileShift-Detail.png)。左边人为限制到 256 × 192，右边针对 1920 × 1440 的格子解码为 1920 × 1441，位图约占 10.6 MiB。左右各显示同一张照片中心的 448 × 300 个显示像素。两边均使用 TileShift 的解码器，实验没有测量 Apple 自带屏保。

- **节能**将目标边长设为均衡档的约 72%，降低内存占用。
- **均衡**按照片进入时的格子大小解码，后续变宽时可能稍微放大。
- **清晰**为滑动中的变宽预留像素，仍受原图分辨率及解码上限约束。

程序允许适当留边以减少裁切，图少时可能只显示一行。可选的本机 Vision 人脸取景默认关闭。动画由 Core Animation 驱动，实际帧率取决于系统和显示器。

## 验证和维护

~~~sh
make -j3 audit-check
make benchmark
build/Profile "$PWD/build/TileShift.saver" "/path/to/photo-folder" 43 -shufflePhotos NO
build/DetailProbe "/path/to/photo.jpg" new-comparison.png
make source
~~~

测试使用临时用户目录和生成的样图，覆盖 38,400 个排版状态、EXIF、子目录增删、取消、跨进程读取、演示隔离、安装和旧版备份。基准使用合成的 29MP JPEG。Profile 在两个隐藏窗口中采样。界面仅估算包含预取的图片缓冲，Profile 还会测量整个进程占用。这些指标无法说明真实锁屏时的峰值、显示帧率或整机功耗。DetailProbe 会写入一张可能含私人内容的对照图，请勿直接提交到仓库。

再次执行 `make install` 可更新。旧版本备份在 `~/Library/Application Support/TileShift/Backups`。回退前请切换到其他屏保，退出应用，再恢复备份。卸载时移走 `~/Applications/TileShift.app` 和 `~/Library/Screen Savers/TileShift.saver`，图集单独保留。`make source` 按文件清单生成 `dist/TileShift-source.zip`。

## 待办

- [ ] 研究独立的桌面壁纸模式，按显示器分辨率优化缩放，支持分屏取景和缓存上限。本版只管理屏幕保护程序，不改动桌面壁纸和锁屏设置。

源码与自绘演示素材采用 [MIT 许可证](LICENSE)。摄影对照图作为单独的发布附件，仅用于说明解码效果，不包含在软件授权内。
