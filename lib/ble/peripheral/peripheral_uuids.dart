/// 标准 BLE UUID（128 位字符串，便于 [bluetooth_low_energy] 使用）。
abstract final class PeripheralUuids {
  static String ble(String short) {
    final s = short.toLowerCase().replaceAll('-', '');
    if (s.length == 4) {
      return '0000${s.toUpperCase()}-0000-1000-8000-00805F9B34FB';
    }
    if (s.length == 8) {
      return '${s.toUpperCase()}-0000-1000-8000-00805F9B34FB';
    }
    return short;
  }

  // Services
  static final heartRate = ble('180D');
  static final cyclingSpeedCadence = ble('1816');
  static final runningSpeedCadence = ble('1814');
  static final cyclingPower = ble('1818');
  static final healthThermometer = ble('1809');
  static final pulseOximeter = ble('1822');
  static final bloodPressure = ble('1810');
  static final weightScale = ble('181D');
  static final environmentalSensing = ble('181A');
  static final immediateAlert = ble('1802');
  static final linkLoss = ble('1803');
  static final txPower = ble('1804');
  static final hid = ble('1812');
  static final battery = ble('180F');
  static final deviceInfo = ble('180A');
  static final custom = ble('FFF0');

  // Heart Rate
  static final heartRateMeasurement = ble('2A37');
  static final bodySensorLocation = ble('2A38');
  static final heartRateControlPoint = ble('2A39');

  // CSC
  static final cscMeasurement = ble('2A5B');
  static final cscFeature = ble('2A5C');
  static final sensorLocation = ble('2A5D');

  // RSC
  static final rscMeasurement = ble('2A53');
  static final rscFeature = ble('2A54');

  // Cycling Power
  static final cyclingPowerMeasurement = ble('2A63');
  static final cyclingPowerFeature = ble('2A65');

  // Thermometer
  static final temperatureMeasurement = ble('2A1C');
  static final temperatureType = ble('2A1D');

  // Pulse Oximeter
  static final plxSpotCheck = ble('2A5E');
  static final plxFeatures = ble('2A60');

  // Blood Pressure
  static final bloodPressureMeasurement = ble('2A35');
  static final bloodPressureFeature = ble('2A49');

  // Weight
  static final weightMeasurement = ble('2A9D');
  static final weightScaleFeature = ble('2A9E');

  // Environmental
  static final temperatureCelsius = ble('2A6E');
  static final humidity = ble('2A6F');

  // Proximity / Find Me
  static final alertLevel = ble('2A06');
  static final txPowerLevel = ble('2A07');

  // Battery / DIS
  static final batteryLevel = ble('2A19');
  static final manufacturerName = ble('2A29');
  static final modelNumber = ble('2A24');

  // HID
  static final hidInformation = ble('2A4A');
  static final reportMap = ble('2A4B');
  static final hidControlPoint = ble('2A4C');
  static final report = ble('2A4D');
  static final protocolMode = ble('2A4E');
  static final bootKeyboardInput = ble('2A22');
  static final bootKeyboardOutput = ble('2A32');
  static final bootMouseInput = ble('2A33');

  // Custom demo
  static final customChar = ble('FFF1');
}
