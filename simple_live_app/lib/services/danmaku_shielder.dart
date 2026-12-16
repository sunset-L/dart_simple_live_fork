import 'package:flutter/foundation.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/services/danmaku_keyword_matcher.dart';
import 'package:simple_live_core/simple_live_core.dart';

/// 弹幕屏蔽规则的唯一实现
///
/// 播放器弹幕与小窗弹幕必须走同一份判断：以前两边各抄一遍循环，
/// 新增规则时很容易只改一边，表现就是「播放器里没了，小窗里还在冒」。
/// 以后所有屏蔽规则都加在这里，两边自动一视同仁。
///
/// 只处理内容层面的过滤，与渲染无关；调用方决定丢不丢、画不画。
class DanmakuShielder {
  const DanmakuShielder._();

  static final _keywordMatcher = DanmakuKeywordMatcher(
    onInvalidRegex: (keyword) => Log.d("关键词：$keyword 正则格式错误"),
  );

  /// 这条弹幕是否应该被丢弃
  ///
  /// 仅按用户自定义关键词或正则过滤；不再内置福袋屏蔽规则。
  static bool shouldBlock(LiveMessage msg) {
    final settings = AppSettingsController.instance;
    final rules = settings.shieldList;
    if (rules.isEmpty) return false;
    final keyword = _keywordMatcher.firstMatch(msg.message, rules,
        revision: settings.shieldRevision);
    if (keyword == null) return false;
    if (!kReleaseMode || settings.logEnable.value) {
      Log.d("关键词：$keyword\n已屏蔽消息内容：${msg.message}");
    }
    return true;
  }
}
