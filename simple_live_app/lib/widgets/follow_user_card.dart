import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/services/follow_service.dart';
import 'package:simple_live_app/widgets/follow_cover_image.dart';
import 'package:simple_live_app/widgets/live_status_badge.dart';
import 'package:simple_live_app/widgets/optically_centered_text.dart';
import 'package:simple_live_app/widgets/shadow_card.dart';

class FollowUserCard extends StatelessWidget {
  final FollowUser item;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  const FollowUserCard({
    required this.item,
    this.onTap,
    this.onLongPress,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      // 只订阅服务已缓存的资料；卡片构建不触发房间资料请求。
      final profile = FollowService.instance.roomProfile(item.id).value;
      final status = item.liveStatus.value;
      final site = Sites.allSites[item.siteId]!;
      final cover = profile?.cover.trim() ?? '';
      final avatar = profile?.userAvatar.trim() ?? '';
      final avatarUrl = avatar.isNotEmpty ? avatar : item.face;
      final title = profile?.title.trim() ?? '';
      final userName = profile?.userName.trim() ?? '';
      final duration = _liveDurationLabel(
        item.liveStartTime ??
            (profile?.status == true ? profile?.showTime : null),
      );

      return ShadowCard(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(8),
                topRight: Radius.circular(8),
              ),
              child: SizedBox(
                height: 110,
                width: double.infinity,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    FollowCoverImage(coverUrl: cover, avatarUrl: avatarUrl),
                    Positioned(
                      right: 6,
                      left: 6,
                      bottom: 6,
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 6,
                                height: 6,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color:
                                      status == 2 ? Colors.green : Colors.grey,
                                ),
                              ),
                              AppStyle.hGap4,
                              Flexible(
                                child: Text(
                                  status == 2
                                      ? duration
                                      : LiveStatusBadge.getStatus(status),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: AppStyle.edgeInsetsA8.copyWith(bottom: 4),
              child: Text(
                title.isNotEmpty ? title : item.userName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Padding(
              padding: AppStyle.edgeInsetsH8.copyWith(bottom: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Image.asset(site.logo, width: 16, height: 16),
                  AppStyle.hGap4,
                  Expanded(
                    child: OpticallyCenteredText(
                      text: userName.isNotEmpty ? userName : item.userName,
                      style: const TextStyle(
                        height: 1.4,
                        fontSize: 12,
                        color: Colors.grey,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    });
  }
}

String _liveDurationLabel(String? value) {
  final start = int.tryParse(value?.trim() ?? '');
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  if (start == null || start <= 0 || start > now) return '直播中';
  final elapsed = Duration(seconds: now - start);
  if (elapsed.inMinutes == 0) return '不足1分钟';
  final hours = elapsed.inHours;
  final minutes = elapsed.inMinutes.remainder(60);
  final hourText = hours > 0 ? '$hours小时' : '';
  final minuteText = minutes > 0 ? '$minutes分钟' : '';
  return '$hourText$minuteText';
}
