import 'dart:async';

import 'package:dio/dio.dart';
import 'package:simple_live_core/src/common/core_error.dart';

/// 一次直播加载的请求作用域，不影响并行的列表、关注等请求。
///
/// 平台接口内部的连续 HTTP 请求共用取消信号，切换房间后尚未发起的
/// 后续请求也会取消，无需改动各平台公开接口。
class LiveRequestScope {
  static final Object _zoneKey = Object();

  final CancelToken _cancelToken = CancelToken();

  static CancelToken? get currentCancelToken =>
      Zone.current[_zoneKey] as CancelToken?;

  bool get isCancelled => _cancelToken.isCancelled;

  Future<T> run<T>(Future<T> Function() action) {
    if (isCancelled) return Future.error(CoreError('请求已取消'));
    return Future.any<T>([
      runZoned(action, zoneValues: {_zoneKey: _cancelToken}),
      _cancelToken.whenCancel.then<T>((_) => throw CoreError('请求已取消')),
    ]);
  }

  void cancel() => _cancelToken.cancel('直播加载已取消');
}
