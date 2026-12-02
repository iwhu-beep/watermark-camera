# 打卡相机 (Watermark Camera)

一款带 **实时定位水印** 的 iOS 拍照/录像应用，支持经纬度、坐标、地址、时间、备注等信息叠加到照片和视频上，并可将拍摄内容自动打包上传到**百度网盘**或通过 **SMTP 邮件**发送。适合考勤打卡、外勤记录、工程记录等场景。

## 功能特性

### 📷 拍摄
- **拍照 / 录像** 双模式，支持前后摄像头切换、闪光灯（自动/开启/关闭）、数字变焦（最高 10 倍）
- **实时定位**：自动获取经纬度（WGS84），支持十进制度 / 度分秒两种格式
- **地址解析**：逆地理编码生成当前地址描述
- **可自定义**：水印字号、垂直位置、备注文本；可手动指定时间、经纬度、地址（覆盖自动获取）
- **延迟拍摄**：支持设置倒计时延迟

### 💧 水印
- 照片左下角半透明信息面板，包含经纬度、坐标、地址、时间、备注
- 视频录制时**逐帧实时叠加水印**
- 渲染基于 Core Image / CALayer 合成，带图层缓存，性能高效

### 💾 存储与管理
- 照片/视频本地副本存储（按日期、备注分组）
- **历史记录**：日历视图浏览、按日期查看
- **拍摄统计**：今日/本周/本月数量与容量、最近 7 天柱状图
- **CSV 导出**：拍摄记录可导出为 CSV
- **缓存管理**：一键清理照片副本、临时 ZIP 与视频

### 📤 上传
- **百度网盘**：OAuth 授权登录，按日期/备注自动分文件夹上传，支持上传进度
- **SMTP 邮件**：配置服务器后可将当天照片按备注分组压缩为 ZIP 并发送邮件
- **ZIP 压缩**：按备注前 2 个字合并分组，或全部合并为单个压缩包，保留原始文件名
- **离线上传队列**：无网络时任务自动入队，网络恢复后自动上传
- **批量重新上传**：历史记录支持批量重新上传

## 项目结构

```
CameraApp/
├── CameraApp.swift              # 应用入口
├── Controllers/
│   └── CameraController.swift   # 相机控制（拍照/录像/变焦/闪光灯/切换）
├── Managers/
│   ├── LocationManager.swift    # 定位与逆地理编码
│   ├── PhotoStore.swift         # 本地照片/视频存储与管理
│   ├── PermissionManager.swift  # 权限管理
│   └── UploadQueueManager.swift # 离线上传队列
├── Models/
│   └── AppSettings.swift        # 全局设置（UserDefaults 持久化）
├── Utilities/
│   ├── ImageWatermark.swift     # 照片水印绘制
│   ├── VideoRecorder.swift      # 视频录制 + 实时水印
│   ├── BaiduUploader.swift      # 百度网盘上传
│   ├── SMTPMailService.swift    # SMTP 邮件发送
│   ├── ZipUtility.swift         # ZIP 压缩
│   └── UIImage+Orientation.swift
└── Views/
    ├── ContentView.swift        # 主界面（拍摄/水印工具）
    ├── HistoryView.swift        # 历史记录 + CSV 导出
    ├── StatisticsView.swift     # 拍摄统计
    ├── SettingsView.swift       # 设置（SMTP/上传/清理）
    ├── SMTPConfigView.swift     # SMTP 配置
    ├── BaiduAuthView.swift      # 百度网盘授权
    ├── CameraPreviewView.swift  # 相机预览
    └── WatermarkToolView.swift  # 水印工具
```

## 环境要求

- iOS 15.0+
- Xcode 16.x（项目使用 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 生成 `.xcodeproj`）
- Swift 5.0+

## 依赖

项目通过 Swift Package Manager 引入：

| 依赖 | 用途 |
|------|------|
| [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) | ZIP 压缩 |
| [SwiftSMTP](https://github.com/Kitura/Swift-SMTP) | SMTP 邮件发送 |

## 构建

项目使用 `project.yml` 描述工程配置，通过 XcodeGen 生成工程文件。

```bash
# 1. 安装 XcodeGen
brew install xcodegen

# 2. 生成 Xcode 工程
xcodegen generate

# 3. 打开并运行
open CameraApp.xcodeproj
```

也可以直接使用仓库内预置的 GitHub Actions 工作流（`.github/workflows/build-ipa.yml`）在 macOS 上自动构建 `.ipa` 并发布到 Releases。

## 百度网盘授权

首次上传百度网盘前需在应用内完成 OAuth 授权登录：

1. 打开「设置」→「百度网盘」
2. 点击授权，跳转百度 OAuth 授权页并登录
3. 授权成功后自动保存 token，无需重复登录

> **配置步骤**：
> 1. 复制 `CameraApp/Secrets.plist.example` → `CameraApp/Secrets.plist`
> 2. 在 `Secrets.plist` 中填写你的百度开放平台 `appKey` 和 `secretKey`
> 3. `Secrets.plist` 已在 `.gitignore` 中，不会被提交到仓库
> 4. CI 构建可在仓库 Actions secrets 中配置 `BAIDU_APP_KEY`、`BAIDU_SECRET_KEY`，workflow 会自动生成 `Secrets.plist`；未配置时 IPA 仍可构建，但百度登录不可用

## SMTP 邮件配置

在「设置」中填写 SMTP 服务器信息（如 QQ 邮箱：`smtp.qq.com:465`，使用授权码作为密码），并指定收件人邮箱。支持 TLS 与 STARTTLS。

## 性能优化说明

近期版本对以下方面进行了优化：

- 水印渲染改用 Core Image / CALayer 合成并缓存文本图层，提升绘制性能
- 照片/视频保存、清理、ZIP 压缩等 I/O 操作移入后台队列，避免阻塞主线程
- 大文件上传读取移出主线程
- 定位仅在精度更优时触发逆地理编码，减少网络请求

## License

本项目未指定开源协议。如需使用请先联系作者。
