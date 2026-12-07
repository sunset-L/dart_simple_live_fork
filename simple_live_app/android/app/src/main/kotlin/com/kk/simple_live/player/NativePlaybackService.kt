package com.kk.simple_live.player

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.IBinder
import android.util.Log
import androidx.media3.common.Player
import com.kk.simple_live.MainActivity
import com.kk.simple_live.R

/** 复用全局播放器，只负责媒体会话与前台通知，不创建第二个播放器或视频输出。 */
class NativePlaybackService : Service() {
    companion object {
        const val ACTION_RETURN = "com.kk.simple_live.RETURN_TO_PLAYBACK"
        private const val ACTION_TOGGLE = "com.kk.simple_live.TOGGLE_PLAYBACK"
        private const val ACTION_STOP = "com.kk.simple_live.STOP_PLAYBACK"
        private const val CHANNEL_ID = "live_playback"
        private const val NOTIFICATION_ID = 1001
        private var instance: NativePlaybackService? = null
        private var startRequested = false

        fun sync(context: Context): Boolean {
            if (!NativePlayerManager.instance.needsPlaybackService()) {
                instance?.finishPlaybackService()
                return false
            }
            val service = instance
            if (service != null && !service.stopping) {
                service.refreshNotification()
                return true
            }
            if (startRequested) return true
            startRequested = true
            try {
                val intent = Intent(context, NativePlaybackService::class.java)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) context.startForegroundService(intent)
                else context.startService(intent)
            } catch (error: RuntimeException) {
                startRequested = false
                Log.w("NativePlaybackService", "Unable to start playback service", error)
                return false
            }
            return true
        }
    }

    private val manager get() = NativePlayerManager.instance
    private lateinit var mediaSession: MediaSession
    private var stopping = false
    private var lastState: State? = null
    private var artworkSource: String? = null
    private var artwork: Bitmap? = null
    private var artworkRequest: NativeAvatar.Request? = null

    private data class State(
        val title: String,
        val artist: String,
        val avatarUrl: String,
        val playing: Boolean,
        val playerState: Int,
        val suppressed: Boolean,
        val failed: Boolean,
        val audioOnly: Boolean,
    )

    override fun onCreate() {
        super.onCreate()
        instance = this
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "直播播放", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "显示正在播放的直播，点击返回播放页"
                    setShowBadge(false)
                    setSound(null, null)
                }
            )
        }
        mediaSession = MediaSession(this, "SimpleLivePlayback").apply {
            setSessionActivity(returnIntent())
            setCallback(object : MediaSession.Callback() {
                override fun onPlay() = manager.setPlaybackFromNotification(true)
                override fun onPause() = manager.setPlaybackFromNotification(false)
                override fun onStop() = manager.stopPlaybackFromNotification()
                override fun onCustomAction(action: String, extras: android.os.Bundle?) {
                    if (action == ACTION_STOP) manager.stopPlaybackFromNotification()
                }
            })
            isActive = true
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        startRequested = false
        stopping = false
        when (intent?.action) {
            ACTION_TOGGLE -> manager.setPlaybackFromNotification(
                manager.playbackServicePlayer()?.playWhenReady != true
            )
            ACTION_STOP -> manager.stopPlaybackFromNotification()
        }
        if (!manager.needsPlaybackService()) {
            finishPlaybackService()
            return START_NOT_STICKY
        }
        refreshNotification(force = true)
        // 进程被系统回收后不能凭过期直播 URL 擅自重启。
        return START_NOT_STICKY
    }

    private fun returnIntent(): PendingIntent {
        val intent = Intent(this, MainActivity::class.java).apply {
            action = ACTION_RETURN
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        return PendingIntent.getActivity(this, 0, intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    private fun actionIntent(action: String, requestCode: Int): PendingIntent = PendingIntent.getService(
        this, requestCode, Intent(this, NativePlaybackService::class.java).setAction(action),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    private fun refreshNotification(force: Boolean = false) {
        if (stopping) return
        val player = manager.playbackServicePlayer() ?: return
        val state = State(
            manager.playbackNotificationTitle(), manager.playbackNotificationArtist(),
            manager.playbackNotificationAvatarUrl(),
            player.playWhenReady, player.playbackState,
            player.playbackSuppressionReason != Player.PLAYBACK_SUPPRESSION_REASON_NONE,
            player.playerError != null,
            manager.isBackgroundAudioOnly(),
        )
        if (!force && state == lastState) return
        lastState = state
        if (artworkSource != state.avatarUrl) {
            artworkRequest?.cancel()
            artworkSource = state.avatarUrl
            artwork = NativeAvatar.placeholder(this)
            artworkRequest = NativeAvatar.loadBitmap(state.avatarUrl) { bitmap ->
                if (!stopping && artworkSource == state.avatarUrl &&
                    manager.playbackNotificationAvatarUrl() == state.avatarUrl &&
                    manager.needsPlaybackService()) {
                    artwork = bitmap
                    refreshNotification(force = true)
                }
            }
        }
        mediaSession.setMetadata(MediaMetadata.Builder()
            .putString(MediaMetadata.METADATA_KEY_TITLE, state.title)
            .putString(MediaMetadata.METADATA_KEY_ARTIST, state.artist)
            .putBitmap(MediaMetadata.METADATA_KEY_ART, artwork)
            .putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, artwork)
            .putBitmap(MediaMetadata.METADATA_KEY_DISPLAY_ICON, artwork).build())
        val playbackState = when {
            !state.playing || state.suppressed -> PlaybackState.STATE_PAUSED
            state.failed -> PlaybackState.STATE_ERROR
            state.playerState == Player.STATE_BUFFERING -> PlaybackState.STATE_BUFFERING
            state.playerState == Player.STATE_ENDED -> PlaybackState.STATE_STOPPED
            state.playerState == Player.STATE_IDLE -> PlaybackState.STATE_CONNECTING
            else -> PlaybackState.STATE_PLAYING
        }
        mediaSession.setPlaybackState(PlaybackState.Builder()
            .setActions(PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or
                PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_STOP)
            .addCustomAction(ACTION_STOP, "停止", android.R.drawable.ic_menu_close_clear_cancel)
            .setState(playbackState, PlaybackState.PLAYBACK_POSITION_UNKNOWN,
                if (player.isPlaying) 1f else 0f).build())
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) Notification.Builder(this, CHANNEL_ID)
            else Notification.Builder(this)
        val notification = builder
            .setSmallIcon(R.drawable.ic_stat_playback)
            .setLargeIcon(artwork)
            .setContentTitle(state.title)
            .setContentText(if (state.audioOnly) "后台仅播放声音 · " + state.artist else state.artist)
            .setContentIntent(returnIntent())
            .setCategory(Notification.CATEGORY_TRANSPORT)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .addAction(Notification.Action.Builder(
                if (state.playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play,
                if (state.playing) "暂停" else "播放", actionIntent(ACTION_TOGGLE, 1)).build())
            .addAction(Notification.Action.Builder(android.R.drawable.ic_menu_close_clear_cancel,
                "停止", actionIntent(ACTION_STOP, 2)).build())
            .setStyle(Notification.MediaStyle().setMediaSession(mediaSession.sessionToken)
                .setShowActionsInCompactView(0, 1))
            .build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
        } else startForeground(NOTIFICATION_ID, notification)
    }

    private fun finishPlaybackService() {
        if (stopping) return
        stopping = true
        artworkRequest?.cancel()
        artworkRequest = null
        artworkSource = null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) stopForeground(STOP_FOREGROUND_REMOVE)
        else @Suppress("DEPRECATION") stopForeground(true)
        stopSelf()
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // 小窗拥有独立生命周期；普通后台听播被用户从最近任务划掉时结束。
        if (!manager.isFloating) manager.stopPlaybackFromNotification()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        startRequested = false
        // 服务异常销毁时不能留下没有通知的后台声音；主动返回播放页则不受影响。
        if (!stopping && manager.needsPlaybackService()) manager.stopPlaybackFromNotification()
        stopping = true
        artworkRequest?.cancel()
        artworkRequest = null
        artwork = null
        mediaSession.isActive = false
        mediaSession.release()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
