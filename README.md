# LunaTV 原生跨平台 App（iPhone / iPad / Mac）

纯原生 SwiftUI + AVPlayer + Apple Metal AI 超分客户端，不依赖任何后端服务器，所有网络环境下可独立运行。

## 内置核心能力
- **内置 AI 超分模型**：完整内置 **Anime4K-v3.2-Upscale-CNN-x2-(M)** 8 层卷积神经网络权重（Metal Compute Shader），离线零下载，在 Apple GPU 上实时 2 倍超分（支持 `原生 / AI 均衡 / AI 强力` 一键切换）。
- **内置智能 m3u8 去广告**：基于 Apple `Network.framework` 的本地轻量代理，自动识别并剔除插播广告分片。
- **多源并发搜索 & 发现**：内置 8 个已验证采集源（魔都动漫、电影天堂、光速、如意、极速、非凡、红牛、iKun），支持在「设置」中自由开关或新增自定义苹果 CMS 源。
- **本地片库**：自动记录播放进度、断点续播与收藏追番。

## 安装方式

### 1. Mac（已编译完成，立即可用）
直接打开或拖入「应用程序」文件夹：
`build/LunaTV.app`

### 2. Android（已编译 APK，立即可用）
直接从 [Releases](https://github.com/nzhi47363-max/LunaTV/releases/tag/v1.0.0) 下载 `LunaTV-1.0.0-android.apk` 发送到安卓手机安装即可（支持 Android 7.0+，内置 Media3 ExoPlayer + OpenGL ES 实时 AI 画质增强 + 本地智能 m3u8 去广告，无需后端）。

### 3. iPhone / iPad（需安装 Xcode）
1. 从 Mac App Store 安装 **Xcode**。
2. 双击打开本目录下的 `LunaTVApp.xcodeproj`。
3. 选中 `LunaTV` Target → **Signing & Capabilities** → 勾选 *Automatically manage signing*，选择你的 Apple ID（若提示 Bundle ID 被占用，把 `com.lunatv.nativeapp` 改成你自己的唯一标识即可）。
4. 用数据线连接 iPhone / iPad，在 Xcode 顶部选择你的设备，点击 **Run (⌘R)** 即可安装到真机。
   - *注：免费个人 Apple ID 签名有效期为 7 天，到期重新点一次 Run 或配合 AltStore/SideStore 续签；付费开发者账号有效期 1 年。*
