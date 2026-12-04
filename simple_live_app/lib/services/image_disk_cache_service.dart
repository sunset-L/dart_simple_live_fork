import 'dart:async';
import 'dart:io';

import 'package:extended_image/extended_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:simple_live_app/app/log.dart';

/// 只维护 extended_image 的图片缓存，不清理账号、日志或其他临时文件。
class ImageDiskCacheService extends GetxService with WidgetsBindingObserver {
  static ImageDiskCacheService get instance =>
      Get.find<ImageDiskCacheService>();

  static const maxSizeBytes = 100 * 1024 * 1024;
  static const targetSizeBytes = 80 * 1024 * 1024;
  static const maxAge = Duration(days: 7);
  static const _maintenanceInterval = Duration(seconds: 30);

  final sizeBytes = RxnInt();
  final clearing = false.obs;
  Future<void> _operations = Future<void>.value();
  String? _directoryPath;
  Future<void>? _sizeRefresh;
  Timer? _maintenanceTimer;
  Timer? _periodicTimer;
  DateTime? _lastMaintenance;
  bool _closed = false;
  bool _maintaining = false;

  @override
  void onInit() {
    super.onInit();
    WidgetsBinding.instance.addObserver(this);
    _periodicTimer = Timer.periodic(const Duration(minutes: 5), (_) {
      scheduleMaintenance();
    });
  }

  @override
  void onReady() {
    super.onReady();
    // 首帧之后再维护已有缓存，不阻塞应用启动或列表请求。
    scheduleMaintenance();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) scheduleMaintenance();
  }

  /// 图片加载完成后合并触发；大量封面同时完成也不会逐张扫描目录。
  void scheduleMaintenance() {
    if (_closed || _maintaining || _maintenanceTimer != null) return;
    const minimumDelay = Duration(seconds: 2);
    var delay = minimumDelay;
    final lastMaintenance = _lastMaintenance;
    if (lastMaintenance != null) {
      final remaining =
          _maintenanceInterval - DateTime.now().difference(lastMaintenance);
      if (remaining > delay) delay = remaining;
    }
    _maintenanceTimer = Timer(delay, () {
      _maintenanceTimer = null;
      unawaited(_maintain());
    });
  }

  Future<void> _maintain() async {
    if (_closed || _maintaining) return;
    _maintaining = true;
    try {
      await _run(_CacheAction.trim);
    } catch (_, stackTrace) {
      // 缓存维护失败不能影响图片显示和播放器。
      Log.e('图片缓存维护失败', stackTrace);
    } finally {
      _lastMaintenance = DateTime.now();
      _maintaining = false;
    }
  }

  Future<void> refreshSize() => _sizeRefresh ??= _refreshSize();

  Future<void> _refreshSize() async {
    try {
      await _run(_CacheAction.measure);
    } catch (_) {
      sizeBytes.value = null;
    } finally {
      _sizeRefresh = null;
    }
  }

  Future<void> clear() async {
    if (clearing.value) return;
    clearing.value = true;
    try {
      await _run(_CacheAction.clear);
      // 清理期间仍可能完成新的图片请求，重新统计实际剩余占用。
      await _run(_CacheAction.measure);
    } finally {
      clearing.value = false;
    }
  }

  Future<void> _run(_CacheAction action) {
    // 自动维护、占用统计和手动清理串行执行，避免相互覆盖统计结果。
    final operation = _operations.then((_) async {
      final directoryPath = _directoryPath ??= await _getDirectoryPath();
      final size = await compute(
        _processImageCache,
        _CacheRequest(directoryPath, action),
      );
      if (!_closed) sizeBytes.value = size;
    });
    _operations =
        operation.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return operation;
  }

  static Future<String> _getDirectoryPath() async {
    final temporaryDirectory = await getTemporaryDirectory();
    return p.join(temporaryDirectory.path, cacheImageFolderName);
  }

  @override
  void onClose() {
    _closed = true;
    _maintenanceTimer?.cancel();
    _periodicTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.onClose();
  }
}

enum _CacheAction { measure, trim, clear }

class _CacheRequest {
  final String directoryPath;
  final _CacheAction action;

  const _CacheRequest(this.directoryPath, this.action);
}

class _CachedImage {
  final File file;
  final FileStat stat;

  const _CachedImage(this.file, this.stat);
}

/// 扫描、排序和删除在独立 isolate 中完成，不占用列表的 UI isolate。
Future<int> _processImageCache(_CacheRequest request) async {
  final directory = Directory(request.directoryPath);
  if (!await directory.exists()) return 0;
  final files = <_CachedImage>[];
  var totalBytes = 0;
  try {
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File) continue;
      final stat = await entity.stat();
      if (stat.type != FileSystemEntityType.file) continue;
      totalBytes += stat.size;
      files.add(_CachedImage(entity, stat));
    }
  } on FileSystemException {
    // 系统可随时回收临时目录，此时视为缓存已清空。
    if (!await directory.exists()) return 0;
    rethrow;
  }
  if (request.action == _CacheAction.measure) return totalBytes;

  files.sort((a, b) => a.stat.modified.compareTo(b.stat.modified));
  final expiresBefore = DateTime.now().subtract(ImageDiskCacheService.maxAge);
  var trimToTarget = false;
  for (final cached in files) {
    final expired = cached.stat.modified.isBefore(expiresBefore);
    if (request.action != _CacheAction.clear && !expired) {
      // 先删除过期图片；仍超限时才按写入时间淘汰到 80 MiB。
      if (totalBytes > ImageDiskCacheService.maxSizeBytes) trimToTarget = true;
      if (!trimToTarget ||
          totalBytes <= ImageDiskCacheService.targetSizeBytes) {
        break;
      }
    }
    final current = await cached.file.stat();
    if (current.type == FileSystemEntityType.notFound) {
      totalBytes -= cached.stat.size;
      continue;
    }
    // 扫描期间图片库可能重新写入同一个 URL，自动维护不删新版本。
    if (request.action != _CacheAction.clear &&
        (current.modified != cached.stat.modified ||
            current.size != cached.stat.size)) {
      totalBytes += current.size - cached.stat.size;
      continue;
    }
    try {
      // 保留目录本身，避免与图片库创建目录/写入缓存的操作冲突。
      await cached.file.delete();
    } on FileSystemException {
      if (await cached.file.exists()) rethrow;
    }
    totalBytes -= cached.stat.size;
  }
  return totalBytes;
}
