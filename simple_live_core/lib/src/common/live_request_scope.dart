import 'dart:async';

import 'package:dio/dio.dart';
import 'package:simple_live_core/src/common/core_error.dart';

/// 一次直播加载的请求作用域，不影响并行的列表、关注等请求。
///
/// 平台接口内部的连续 HTTP 请求共用取消信号，切换房间后尚未发起的
/// 后续请求也会取消，无需改动各平台公开接口。
class LiveRequestScope {
  static final Object _zoneKey = Object();

  final _activeRequests = <void Function()>{};
  bool _cancelled = false;

  static CancelToken? get currentCancelToken =>
      Zone.current[_zoneKey] as CancelToken?;

  bool get isCancelled => _cancelled;

  Future<T> run<T>(Future<T> Function() action, {Duration? timeout}) {
    if (isCancelled) return Future.error(CoreError('请求已取消'));
    final token = CancelToken();
    final result = Completer<T>();
    Timer? timer;
    void cancelRequest() {
      timer?.cancel();
      token.cancel('直播加载已取消');
      result.completeError(CoreError('请求已取消'));
    }

    _activeRequests.add(cancelRequest);
    if (timeout != null) {
      timer = Timer(timeout, () {
        if (!_activeRequests.remove(cancelRequest)) return;
        token.cancel('直播请求超时');
        result.completeError(TimeoutException('直播请求超时', timeout));
      });
    }
    Future<T>.sync(() => runZoned(action, zoneValues: {_zoneKey: token})).then(
      (value) {
        if (_activeRequests.remove(cancelRequest)) {
          timer?.cancel();
          result.complete(value);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (_activeRequests.remove(cancelRequest)) {
          timer?.cancel();
          result.completeError(error, stackTrace);
        }
      },
    );
    return result.future;
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final requests = _activeRequests.toList();
    _activeRequests.clear();
    for (final cancelRequest in requests) {
      cancelRequest();
    }
  }
}
