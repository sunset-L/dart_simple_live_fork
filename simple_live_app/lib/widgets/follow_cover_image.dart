import 'package:extended_image/extended_image.dart';
import 'package:flutter/material.dart';
import 'package:simple_live_app/services/image_disk_cache_service.dart';

/// 在父级提供的有限尺寸内显示封面，并在更新 URL 时保留上一张可用图。
///
/// 同一房间应保留此组件的 State；切换房间时使用房间 ID 作为 key，
/// 不要使用会随刷新变化的封面 URL 作为 key。
class FollowCoverImage extends StatefulWidget {
  final String coverUrl;
  final String avatarUrl;

  const FollowCoverImage({
    required this.coverUrl,
    required this.avatarUrl,
    super.key,
  });

  @override
  State<FollowCoverImage> createState() => _FollowCoverImageState();
}

class _FollowCoverImageState extends State<FollowCoverImage> {
  String? _sourceUrl;

  @override
  void initState() {
    super.initState();
    _updateSourceUrl();
  }

  @override
  void didUpdateWidget(covariant FollowCoverImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _updateSourceUrl();
  }

  void _updateSourceUrl() {
    final cover = _imageUrl(widget.coverUrl);
    final avatar = _imageUrl(widget.avatarUrl);
    // 两个 URL 都暂时缺失时保留原节点，避免卸载库仍持有的好图。
    if (cover.isNotEmpty || avatar.isNotEmpty) {
      _sourceUrl = cover.isNotEmpty ? cover : avatar;
    }
  }

  @override
  Widget build(BuildContext context) {
    final sourceUrl = _sourceUrl;
    return SizedBox.expand(
      child: sourceUrl == null
          ? _placeholder()
          : ExtendedImage.network(
              sourceUrl,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              loadStateChanged: (state) {
                if (state.extendedImageLoadState == LoadState.completed) {
                  ImageDiskCacheService.instance.scheduleMaintenance();
                }
                // 换图和失败时也可能仍有旧图；由库持有并管理其生命周期。
                if (state.extendedImageInfo != null) {
                  return state.completedWidget;
                }
                if (state.extendedImageLoadState == LoadState.failed) {
                  return _avatarPlaceholder(sourceUrl);
                }
                return _placeholder();
              },
            ),
    );
  }

  Widget _avatarPlaceholder(String failedUrl) {
    final avatar = _imageUrl(widget.avatarUrl);
    // 原请求已经是头像时，不为相同的失败 URL 再创建一次请求。
    if (avatar.isEmpty || avatar == failedUrl) return _placeholder();
    return ColoredBox(
      color: Colors.black12,
      child: Center(
        child: ClipOval(
          child: ExtendedImage.network(
            avatar,
            width: 48,
            height: 48,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            loadStateChanged: (state) {
              if (state.extendedImageLoadState == LoadState.completed) {
                ImageDiskCacheService.instance.scheduleMaintenance();
              }
              if (state.extendedImageInfo != null) {
                return state.completedWidget;
              }
              return const Icon(Icons.person, color: Colors.grey, size: 40);
            },
          ),
        ),
      ),
    );
  }

  Widget _placeholder() {
    return const ColoredBox(
      color: Colors.black12,
      child: Center(
        child: Icon(Icons.person, color: Colors.grey, size: 40),
      ),
    );
  }
}

String _imageUrl(String value) {
  final url = value.trim();
  return url.startsWith('//') ? 'https:$url' : url;
}
