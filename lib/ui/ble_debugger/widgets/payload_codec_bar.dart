import 'package:flutter/material.dart';
import 'package:sifli_companion/ble/ble_payload_codec.dart';

/// 载荷编码格式切换条。
class PayloadCodecBar extends StatelessWidget {
  /// 创建编码格式切换条。
  const PayloadCodecBar({
    super.key,
    required this.value,
    required this.onChanged,
  });

  /// 当前选中的编码格式。
  final BlePayloadFormat value;

  /// 用户切换格式时的回调。
  final ValueChanged<BlePayloadFormat> onChanged;

  @override
  Widget build(BuildContext context) {
    return SegmentedButton<BlePayloadFormat>(
      segments: [
        for (final f in BlePayloadFormat.values)
          ButtonSegment(
            value: f,
            label: Text(BlePayloadCodec.formatLabel(f)),
          ),
      ],
      selected: {value},
      onSelectionChanged: (s) {
        if (s.isNotEmpty) onChanged(s.first);
      },
    );
  }
}
