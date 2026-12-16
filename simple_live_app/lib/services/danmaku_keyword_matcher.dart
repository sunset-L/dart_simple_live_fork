/// 缓存当前屏蔽规则的 Pattern，规则增删时只编译新增的正则。
class DanmakuKeywordMatcher {
  final void Function(String keyword)? onInvalidRegex;
  final _patterns = <String, Pattern?>{};
  final _ordered = <(String, Pattern)>[];
  int? _revision;

  DanmakuKeywordMatcher({this.onInvalidRegex});

  String? firstMatch(String message, Set<String> keywords, {int? revision}) {
    // 未提供版本的调用方可以原地修改集合，仍按本次顺序匹配。
    if (revision == null || _revision != revision) {
      _revision = revision;
      _ordered.clear();
      _patterns.removeWhere((keyword, _) => !keywords.contains(keyword));
      for (final keyword in keywords) {
        final pattern = _patterns.putIfAbsent(keyword, () => _compile(keyword));
        if (pattern != null) _ordered.add((keyword, pattern));
      }
    }

    for (final (keyword, pattern) in _ordered) {
      if (message.contains(pattern)) return keyword;
    }
    return null;
  }

  Pattern? _compile(String keyword) {
    if (!keyword.startsWith('/') ||
        !keyword.endsWith('/') ||
        keyword.length <= 2) {
      return keyword;
    }
    try {
      return RegExp(keyword.substring(1, keyword.length - 1));
    } on FormatException {
      onInvalidRegex?.call(keyword);
      return null;
    }
  }
}
