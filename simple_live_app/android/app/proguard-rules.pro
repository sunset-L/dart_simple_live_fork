#Flutter Wrapper
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.**  { *; }
-keep class io.flutter.util.**  { *; }
-keep class io.flutter.view.**  { *; }
-keep class io.flutter.**  { *; }
-keep class io.flutter.plugins.**  { *; }
-keep class de.prosiebensat1digital.** { *; }
-dontwarn io.flutter.embedding.**

# Media3 / ExoPlayer
# 使用各 Media3 AAR 自带的 consumer rules 保留反射入口，让 R8 裁剪未使用代码。
-dontwarn androidx.media3.**

# 原生播放器通道
-keep class com.kk.simple_live.player.** { *; }
-keepclassmembers class com.kk.simple_live.player.** { *; }
-ignorewarnings
