final _decimalInteger = RegExp(r'^-?\d+$');

/// 状态接口只接受整数或十进制整数字符串，其余值视为未知。
int? parseLiveStatusInteger(Object? value) {
  if (value is num && value.isFinite && value == value.truncateToDouble()) {
    return value.toInt();
  }
  if (value is String) {
    final decimal = value.trim();
    if (_decimalInteger.hasMatch(decimal)) return int.tryParse(decimal);
  }
  return null;
}

T? asT<T>(dynamic value) {
  if (value is T) {
    return value;
  }
  return null;
}
