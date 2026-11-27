# LE Audio ASCS adb 测试入口

给 BLE 调试助手 App 增加一个 **adb 可触发**的 LE Audio ASCS 控制面冒烟入口，
复用现有 `flutter_blue_plus` 栈，不改 UI、不改 `BleManager`、不新增 pub 依赖。

它只做：

```
连接 → 配对(bond) → 发现服务 → 写 ASCS Config Codec / QoS / Enable → 读 Sink ASE
```

不创建 CIS，也不播放音频。

## 1. 新增 / 修改文件

| 文件 | 说明 |
| --- | --- |
| `android/app/src/main/kotlin/com/sifli/ble_debugger/LeaTestReceiver.kt` | 新增。导出广播接收器 + 内存命令总线 `LeaCommandBus`（tag `LEA_TEST`）。 |
| `android/app/src/main/kotlin/com/sifli/ble_debugger/MainActivity.kt` | 新增 `ble_debugger/lea` MethodChannel、命令总线 attach、`onNewIntent`、`onDestroy`，以及 Dart 日志镜像。 |
| `android/app/src/main/AndroidManifest.xml` | 注册 `exported` receiver，action `com.sifli.ble_debugger.LEA`。 |
| `lib/ble/lea_test_bridge.dart` | 新增。Dart 侧命令处理、串行队列、ASCS 报文构造与 GATT 收发。 |
| `lib/main.dart` | `BleManager().init()` 后调用 `LeaTestBridge.instance.init()`。 |

## 2. 前置条件

1. 手机已安装本 APK 并**至少打开过一次 App**，授予「附近的设备 / 蓝牙」权限；
   也可用 adb 直接授权（Android 12+）：

   ```bash
   adb shell pm grant com.sifli.ble_debugger android.permission.BLUETOOTH_SCAN
   adb shell pm grant com.sifli.ble_debugger android.permission.BLUETOOTH_CONNECT
   ```

2. 手机蓝牙已打开，目标板已上电并广播。
3. App 进程存活（广播命令先进入内存队列，进程被杀会丢；见「已知限制」）。
4. 另开一个终端看日志：

   ```bash
   adb logcat -c
   adb logcat -s LEA_TEST
   ```

## 3. adb 命令

广播必须带 `-n` 显式组件（Android 8+ 对隐式广播有限制）：

```bash
adb shell am broadcast -a com.sifli.ble_debugger.LEA \
  -n com.sifli.ble_debugger/.LeaTestReceiver \
  --es op status
```

### 3.1 完整流程

```bash
# 1) 连接（失败自动重试 2 次，共 3 次）
adb shell am broadcast -a com.sifli.ble_debugger.LEA \
  -n com.sifli.ble_debugger/.LeaTestReceiver \
  --es op connect --es addr AA:BB:CC:DD:EE:FF

# 2) 配对（已连接时才能调；手机弹出配对框需用户点“配对”）
adb shell am broadcast -a com.sifli.ble_debugger.LEA \
  -n com.sifli.ble_debugger/.LeaTestReceiver --es op bond

# 3) 清 GATT 缓存并发现服务（找 0x184E / CP 0x2BC6 / Sink ASE 0x2BC4）
adb shell am broadcast -a com.sifli.ble_debugger.LEA \
  -n com.sifli.ble_debugger/.LeaTestReceiver --es op discover

# 4) 读一次 Sink ASE
adb shell am broadcast -a com.sifli.ble_debugger.LEA \
  -n com.sifli.ble_debugger/.LeaTestReceiver --es op read_ase

# 5) Config Codec（默认 48k/10ms/100B mono FL）
adb shell am broadcast -a com.sifli.ble_debugger.LEA \
  -n com.sifli.ble_debugger/.LeaTestReceiver --es op ase_config --ei ase 1

# 6) QoS（默认 CIG/CIS 0、SDU interval 10000us、max_sdu 100、RTN 2、latency 100ms、PD 40000us）
adb shell am broadcast -a com.sifli.ble_debugger.LEA \
  -n com.sifli.ble_debugger/.LeaTestReceiver --es op ase_qos --ei ase 1

# 7) Enable（默认 metadata 03 02 06 00）
adb shell am broadcast -a com.sifli.ble_debugger.LEA \
  -n com.sifli.ble_debugger/.LeaTestReceiver --es op ase_enable --ei ase 1

# 8) 再读 ASE，确认状态推进
adb shell am broadcast -a com.sifli.ble_debugger.LEA \
  -n com.sifli.ble_debugger/.LeaTestReceiver --es op read_ase

# 9) 任意时刻看汇总状态
adb shell am broadcast -a com.sifli.ble_debugger.LEA \
  -n com.sifli.ble_debugger/.LeaTestReceiver --es op status
```

> 每条命令由 Dart 侧串行执行；连续 adb 发送不会并发写 GATT。
> 若设备地址变化，可在任意命令追加 `--es addr AA:BB:...` 切换目标。

### 3.2 覆盖报文参数

| extra | 类型 | 默认 | 说明 |
| --- | --- | --- | --- |
| `op` | string | 必填 | `connect/bond/discover/ase_config/ase_qos/ase_enable/read_ase/status` |
| `addr` | string | 上次 | 设备 MAC / Android 设备 id |
| `ase` | int | `1` | ASE id |
| `cfg` | hex string | 内置 16 B CSC | **只覆盖 Config Codec 的 CSC 字节**（长度自动写入 `cc_len`） |
| `meta` | hex string | `03020600` | **覆盖 Enable 的 metadata 字节**（长度自动写入 `meta_len`） |
| `cig` | int | `0` | QoS CIG id |
| `cis` | int | `0` | QoS CIS id |
| `sdu_interval` | int | `10000` | QoS SDU interval（us，LE24） |
| `max_sdu` | int | `100` | QoS Max SDU（LE16） |
| `rtn` | int | `2` | QoS RTN |
| `latency` | int | Config `10` / QoS `100` | Config 的 target latency 字节；QoS 的 max transport latency（ms）。同一 extra 同时作用于两者 |
| `pd` | int | `40000` | QoS presentation delay（us，LE24） |
| `phy` | int | `2` | 可选扩展；Config/QoS 的 PHY 字节（`1`=LE 1M，`2`=LE 2M） |

hex 字符串兼容空格、`0x`、冒号、逗号；示例：

```bash
# 自定义 CSC（48k/10ms/单声道 FL）
adb shell am broadcast -a com.sifli.ble_debugger.LEA \
  -n com.sifli.ble_debugger/.LeaTestReceiver --es op ase_config \
  --es cfg "02 01 08 02 02 01 05 03 01 00 00 00 03 04 64 00"

# 自定义 metadata
adb shell am broadcast -a com.sifli.ble_debugger.LEA \
  -n com.sifli.ble_debugger/.LeaTestReceiver --es op ase_enable --es meta 03020600
```

也可以无空格（最稳妥，避免 adb shell 引号差异）：

```bash
--es cfg 02010802020105030100000003046400
```

### 3.3 应用已在前台时的替代入口

```bash
adb shell am start -n com.sifli.ble_debugger/.MainActivity -e op status
```

`MainActivity` 的 `onNewIntent` 会解析同样的 `op/addr/...` extra。
注意冷启动时该路径不保证生效，**首选广播入口**。

## 4. 默认 ASCS 报文

以下为 zblue 风格报文，均带 `num_ases` 字节。

### Config Codec（27 B）

```text
01 01 01 0A 02 06 00 00 00 00 10 02 01 08 02 02 01 05 03 01 00 00 00 03 04 64 00
```

- `01` opcode、`01` num_ases、`01` ase、`0A` target latency、`02` PHY
- `06 00 00 00 00` codec id（LC3）
- `10` cc_len（16）+ `02 01 08 02 02 01 05 03 01 00 00 00 03 04 64 00` CSC

### QoS（18 B）

```text
02 01 01 00 00 10 27 00 00 02 64 00 02 64 00 40 9C 00
```

### Enable（8 B）

```text
03 01 01 04 03 02 06 00
```

## 5. logcat 判据

过滤：`adb logcat -s LEA_TEST`（Dart 日志也会镜像到该 tag）。

| 阶段 | 期望日志 |
| --- | --- |
| 广播到达 | `broadcast op=connect extras=(...)` |
| 通道投递 | `channel attached, pending=0` / `delivered op=connect result=true` |
| Dart 启动 | `dart bridge initialized` |
| 连接 | `dart connect attempt 1/3 addr=...` → `dart connect ok ... mtu=...` |
| 配对 | `dart bond pre state=none` → `dart createBond start ...` → `dart bond done state=bonded` |
| 发现 | `dart discover ok services=N` → `dart discover: CP 0x2BC6 ready` |
| 写控制点 | `dart ase_config tx=... len=27 mtu=23 longWrite=true` |
| 响应 | `dart ase_config rx=... len=...`；超时则 `dart ase_config response timeout (5s)` |
| ASE 状态 | `dart read_ase raw=... id=1 state=0(idle)` |

测试成功的最低判据：

1. `connect ok` 里有非 0 `mtu`；
2. `bond done state=bonded`；
3. `discover: CP 0x2BC6 ready` 且 `Sink ASE 0x2BC4 ready`；
4. `ase_config/ase_qos/ase_enable` 均有 `rx=`（控制点返回）；
5. `read_ase` 的状态按 `idle → codec-configured → qos-configured → enabling/streaming` 推进。

`AppLog` 私有文件同样记录：`…/files/logs/app_YYYYMMDD.log`（可用 App 内日志页查看）。

## 6. 已知限制

1. **只做 ASCS 控制面**：App 不创建 CIS、不建立 ISO 数据通路、不播放音频。
   因此即使 Enable 成功，ASE 也可能停在 `enabling`/`streaming` 而没有真实音频。
2. **必须先 bond**：多数 zblue 栈要求链路加密后才允许写 ASCS 控制点。
   配对弹框需要用户点一次确认，程序无法代替。
3. **需要 App 进程存活**：广播命令在 `LeaCommandBus` 内存队列中缓存（最多 32 条，
   超出丢最旧）；进程被杀或系统回收后队列丢失。广播本身不会自动拉起 Flutter 引擎。
4. **运行时权限**：未授予 `BLUETOOTH_SCAN/CONNECT` 时 `connect` 会直接失败；
   可用 `adb shell pm grant` 或先在 UI 里授予。
5. `clearGattCache()` 为尽力而为，部分机型/系统无效；服务列表仍旧时需重启蓝牙或重新配对。
6. 控制点响应等待固定 5 s；慢设备可能超时。日志里的 `response timeout` 只表示
   没收到 notify，不等于设备拒绝，需结合板端日志判断。
7. MTU < 30 时使用长写（prepare write）；设备不支持长写会失败（默认 MTU 通常已 ≥ 247）。
8. `latency` 同时覆盖 Config 的 target latency（默认 10）与 QoS 的
   max transport latency（默认 100），两者无法通过一次广播分别指定。
9. `status` 的 `enc=` 是 **按 bond 推断**，`flutter_blue_plus` 没有暴露链路加密查询接口。
10. receiver 为 `android:exported="true"`，同机任意应用都能发同名广播触发 BLE 操作；
    该入口面向调试/测试，正式发行版应移除或加签名级权限保护。
11. 未改动 UI、`BleManager`、现有 pub 依赖。

## 7. 构建

```bash
./scripts/build.sh apk --debug
# 产物：build/app/outputs/flutter-apk/app-debug.apk
```

`scripts/build.sh` 会先执行 `sync_version.sh` 更新 `pubspec.yaml` 的版本号，属预期行为。
