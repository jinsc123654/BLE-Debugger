/// 常见 BLE SIG 服务 / 特征 UUID → 友好名。
///
/// 支持短 UUID（`180D`）、无连字符、完整 128 位等形式。
abstract final class BleGattNames {
  /// 规范化为小写、带连字符的 Bluetooth Base UUID。
  static String normalizeKey(String uuid) {
    var s = uuid.toLowerCase().replaceAll(RegExp(r'[^0-9a-f]'), '');
    if (s.length == 4) {
      s = '0000${s}00001000800000805f9b34fb';
    } else if (s.length == 8) {
      s = '${s}00001000800000805f9b34fb';
    }
    if (s.length != 32) return uuid.toLowerCase();
    return '${s.substring(0, 8)}-${s.substring(8, 12)}-'
        '${s.substring(12, 16)}-${s.substring(16, 20)}-${s.substring(20)}';
  }

  /// 服务友好名；未知时返回 `Unknown Service`。
  static String serviceName(String uuid) =>
      _services[normalizeKey(uuid)] ?? 'Unknown Service';

  /// 特征友好名；未知时返回 `Characteristic`。
  static String characteristicName(String uuid) =>
      _characteristics[normalizeKey(uuid)] ?? 'Characteristic';

  static const Map<String, String> _services = {
    '00001800-0000-1000-8000-00805f9b34fb': 'Generic Access',
    '00001801-0000-1000-8000-00805f9b34fb': 'Generic Attribute',
    '0000180a-0000-1000-8000-00805f9b34fb': 'Device Information',
    '0000180f-0000-1000-8000-00805f9b34fb': 'Battery Service',
    '0000180d-0000-1000-8000-00805f9b34fb': 'Heart Rate',
    '00001809-0000-1000-8000-00805f9b34fb': 'Health Thermometer',
    '00001810-0000-1000-8000-00805f9b34fb': 'Blood Pressure',
    '0000181d-0000-1000-8000-00805f9b34fb': 'Weight Scale',
    '00001822-0000-1000-8000-00805f9b34fb': 'Pulse Oximeter',
    '00001814-0000-1000-8000-00805f9b34fb': 'Running Speed and Cadence',
    '00001816-0000-1000-8000-00805f9b34fb': 'Cycling Speed and Cadence',
    '00001818-0000-1000-8000-00805f9b34fb': 'Cycling Power',
    '0000181a-0000-1000-8000-00805f9b34fb': 'Environmental Sensing',
    '00001802-0000-1000-8000-00805f9b34fb': 'Immediate Alert',
    '00001803-0000-1000-8000-00805f9b34fb': 'Link Loss',
    '00001804-0000-1000-8000-00805f9b34fb': 'Tx Power',
    '00001812-0000-1000-8000-00805f9b34fb': 'Human Interface Device',
    '00001805-0000-1000-8000-00805f9b34fb': 'Current Time',
    '0000180c-0000-1000-8000-00805f9b34fb': 'Glucose',
    '0000fff0-0000-1000-8000-00805f9b34fb': 'Custom Service',
  };

  static const Map<String, String> _characteristics = {
    '00002a00-0000-1000-8000-00805f9b34fb': 'Device Name',
    '00002a01-0000-1000-8000-00805f9b34fb': 'Appearance',
    '00002a04-0000-1000-8000-00805f9b34fb':
        'Peripheral Preferred Connection Parameters',
    '00002a05-0000-1000-8000-00805f9b34fb': 'Service Changed',
    '00002b29-0000-1000-8000-00805f9b34fb': 'Client Supported Features',
    '00002b3a-0000-1000-8000-00805f9b34fb': 'Server Supported Features',
    '00002b2a-0000-1000-8000-00805f9b34fb': 'Database Hash',
    '00002a19-0000-1000-8000-00805f9b34fb': 'Battery Level',
    '00002a29-0000-1000-8000-00805f9b34fb': 'Manufacturer Name String',
    '00002a24-0000-1000-8000-00805f9b34fb': 'Model Number String',
    '00002a25-0000-1000-8000-00805f9b34fb': 'Serial Number String',
    '00002a26-0000-1000-8000-00805f9b34fb': 'Firmware Revision String',
    '00002a27-0000-1000-8000-00805f9b34fb': 'Hardware Revision String',
    '00002a28-0000-1000-8000-00805f9b34fb': 'Software Revision String',
    '00002a37-0000-1000-8000-00805f9b34fb': 'Heart Rate Measurement',
    '00002a38-0000-1000-8000-00805f9b34fb': 'Body Sensor Location',
    '00002a39-0000-1000-8000-00805f9b34fb': 'Heart Rate Control Point',
    '00002a5b-0000-1000-8000-00805f9b34fb': 'CSC Measurement',
    '00002a5c-0000-1000-8000-00805f9b34fb': 'CSC Feature',
    '00002a5d-0000-1000-8000-00805f9b34fb': 'Sensor Location',
    '00002a53-0000-1000-8000-00805f9b34fb': 'RSC Measurement',
    '00002a54-0000-1000-8000-00805f9b34fb': 'RSC Feature',
    '00002a63-0000-1000-8000-00805f9b34fb': 'Cycling Power Measurement',
    '00002a65-0000-1000-8000-00805f9b34fb': 'Cycling Power Feature',
    '00002a1c-0000-1000-8000-00805f9b34fb': 'Temperature Measurement',
    '00002a1d-0000-1000-8000-00805f9b34fb': 'Temperature Type',
    '00002a35-0000-1000-8000-00805f9b34fb': 'Blood Pressure Measurement',
    '00002a49-0000-1000-8000-00805f9b34fb': 'Blood Pressure Feature',
    '00002a9d-0000-1000-8000-00805f9b34fb': 'Weight Measurement',
    '00002a9e-0000-1000-8000-00805f9b34fb': 'Weight Scale Feature',
    '00002a5e-0000-1000-8000-00805f9b34fb': 'PLX Spot-Check Measurement',
    '00002a60-0000-1000-8000-00805f9b34fb': 'PLX Features',
    '00002a6e-0000-1000-8000-00805f9b34fb': 'Temperature Celsius',
    '00002a6f-0000-1000-8000-00805f9b34fb': 'Humidity',
    '00002a06-0000-1000-8000-00805f9b34fb': 'Alert Level',
    '00002a07-0000-1000-8000-00805f9b34fb': 'Tx Power Level',
    '00002a4a-0000-1000-8000-00805f9b34fb': 'HID Information',
    '00002a4b-0000-1000-8000-00805f9b34fb': 'Report Map',
    '00002a4c-0000-1000-8000-00805f9b34fb': 'HID Control Point',
    '00002a4d-0000-1000-8000-00805f9b34fb': 'Report',
    '00002a4e-0000-1000-8000-00805f9b34fb': 'Protocol Mode',
    '00002a22-0000-1000-8000-00805f9b34fb': 'Boot Keyboard Input Report',
    '00002a32-0000-1000-8000-00805f9b34fb': 'Boot Keyboard Output Report',
    '00002a33-0000-1000-8000-00805f9b34fb': 'Boot Mouse Input Report',
    '0000fff1-0000-1000-8000-00805f9b34fb': 'Custom Characteristic',
  };
}
