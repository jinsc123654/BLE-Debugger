# BLE 调试助手

Android 上的 BLE 调试工具，支持中心模式多设备连接，以及外围模式 GATT 广播与自定义设备模拟。

当前版本：**v1.0.2**

## 下载

安装包见仓库 [Releases](https://github.com/jinsc123654/BLE-Debugger/releases)（即将发布 v1.0.2）。

## 功能概览

- **设备（中心模式）**：扫描附近 BLE、连接/断开、查看广播详情与 RSSI、GATT 服务与特征值读写/通知、收发日志与导出
- **外围模式**：预设场景模拟、自定义 GATT 广播配置，开始/停止广播
- **设置**：语言（中/英）、编码格式、屏幕常亮、关于与日志等

## 环境要求

- Android 设备（需支持蓝牙低功耗）
- 使用时授予蓝牙与定位相关权限

## 从源码构建（可选）

```bash
# 同步版本号（读取 version.name，写入构建号）
./scripts/sync_version.sh

# 构建 APK
./scripts/build.sh
# 或
flutter build apk --release
```

需要本机已安装 [Flutter](https://docs.flutter.dev/get-started/install) SDK。

## License

[MIT](LICENSE)
