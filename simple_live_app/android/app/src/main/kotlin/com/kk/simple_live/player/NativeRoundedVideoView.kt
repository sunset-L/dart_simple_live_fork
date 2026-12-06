package com.kk.simple_live.player

import android.content.Context
import android.graphics.PixelFormat
import android.graphics.SurfaceTexture
import android.opengl.EGL14
import android.opengl.GLES11Ext
import android.opengl.GLES20
import android.opengl.GLSurfaceView
import android.opengl.Matrix
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Surface
import android.view.SurfaceHolder
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.util.Collections
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.atomic.AtomicBoolean
import javax.microedition.khronos.egl.EGLConfig
import javax.microedition.khronos.opengles.GL10

/**
 * 使用独立 RGBA Surface 合成真实透明圆角。仅改变几何 alpha，不补偿视频颜色。
 *
 * 三个回调均在主线程。销毁回调必须同步解绑解码器，返回后本 View 才释放输入资源；
 * 调用方不能释放回调中的 Surface，也不能释放系统 Holder 的 Surface。
 * release 为终止操作，移除后请新建 View，不复用已释放实例。
 *
 * external OES 的 SDR 颜色转换由系统/驱动完成，仍需实机核验；不宣称与解码直出完全一致。
 */
class NativeRoundedVideoView(
    context: Context,
    private val onSurfaceAvailable: (Surface) -> Unit,
    private val onSurfaceDestroyed: (Surface) -> Unit,
    private val onFrameRendered: (Surface) -> Unit,
    private val onOutputError: () -> Unit = {}
) : GLSurfaceView(context) {
    private class DecoderInput(
        val texture: SurfaceTexture,
        val surface: Surface,
        val textureId: Int,
        val contextId: Long
    ) {
        val framePending = AtomicBoolean(false)
        val cleanupQueued = AtomicBoolean(false)
        val nativeReleased = AtomicBoolean(false)
        @Volatile var retired = false
        var hasFrame = false
        var notifiedGeneration = -1L
        val transform = FloatArray(16).apply { Matrix.setIdentityM(this, 0) }
    }

    private data class TextureHandle(val id: Int, val contextId: Long)

    private val mainHandler = Handler(Looper.getMainLooper())
    private val inputs = Collections.newSetFromMap(ConcurrentHashMap<DecoderInput, Boolean>())
    private val pendingTextureDeletes = ConcurrentLinkedQueue<TextureHandle>()
    private val outputFailed = AtomicBoolean(false)
    @Volatile private var released = false
    @Volatile private var paused = false
    @Volatile private var windowAvailable = false
    @Volatile private var windowGeneration = 0L
    @Volatile private var radiusPx = 0f
    @Volatile private var currentInput: DecoderInput? = null
    private var publishedInput: DecoderInput? = null
    private var publishedGeneration = -1L
    private var glThreadExited = false
    private val roundedRenderer = RoundedRenderer()

    init {
        setEGLContextClientVersion(2)
        setEGLConfigChooser(8, 8, 8, 8, 0, 0)
        holder.setFormat(PixelFormat.TRANSLUCENT)
        setZOrderOnTop(false)
        setPreserveEGLContextOnPause(false)
        setRenderer(roundedRenderer)
        renderMode = RENDERMODE_WHEN_DIRTY
    }

    fun setCornerRadius(radiusPx: Float) {
        this.radiusPx = if (radiusPx.isFinite()) radiusPx.coerceAtLeast(0f) else 0f
        if (!released) requestRender()
    }

    override fun surfaceCreated(holder: SurfaceHolder) {
        windowGeneration++
        windowAvailable = !released
        super.surfaceCreated(holder)
    }

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        windowAvailable = false
        windowGeneration++
        retireAllInputs()
        // GLSurfaceView 在这里等待 GL 停止使用窗口；GL 线程不得等待主线程回调。
        super.surfaceDestroyed(holder)
    }

    override fun onPause() {
        if (Looper.myLooper() != Looper.getMainLooper()) { mainHandler.post { onPause() }; return }
        paused = true
        windowGeneration++
        retireAllInputs()
        super.onPause()
    }

    override fun onResume() {
        if (Looper.myLooper() != Looper.getMainLooper()) { mainHandler.post { onResume() }; return }
        if (released) return
        paused = false
        windowGeneration++
        super.onResume()
        requestRender()
    }

    fun release() {
        if (Looper.myLooper() != Looper.getMainLooper()) { mainHandler.post { release() }; return }
        if (released) return
        released = true
        windowAvailable = false
        windowGeneration++
        retireAllInputs()
        queueEvent { roundedRenderer.releaseGlResources() }
    }

    override fun onDetachedFromWindow() {
        release()
        try {
            super.onDetachedFromWindow()
        } finally {
            // requestExitAndWait 可先于 queueEvent 执行；线程结束后兜底释放 Java/native 资源。
            // GL 对象由已销毁的 EGL context 回收，不能在主线程调用 glDelete。
            glThreadExited = true
            inputs.toList().forEach { releaseNativeInput(it) }
            currentInput = null
            pendingTextureDeletes.clear()
        }
    }

    private fun canRender(): Boolean = !released && !outputFailed.get() && !paused && windowAvailable

    private fun reportOutputError(message: String, error: RuntimeException) {
        Log.e(TAG, message, error)
        if (!outputFailed.compareAndSet(false, true)) return
        mainHandler.post {
            if (!released) {
                retireAllInputs()
                onOutputError()
            }
        }
    }

    private fun retireAllInputs() {
        withdrawPublishedInput()
        inputs.toList().forEach { retireInput(it) }
    }

    private fun withdrawPublishedInput(input: DecoderInput? = publishedInput) {
        if (input == null || publishedInput !== input) return
        publishedInput = null
        publishedGeneration = -1L
        runCatching { onSurfaceDestroyed(input.surface) }
            .onFailure { Log.w(TAG, "Unable to detach rounded video input", it) }
    }

    private fun retireInput(input: DecoderInput) {
        input.retired = true
        withdrawPublishedInput(input)
        if (!input.cleanupQueued.compareAndSet(false, true)) return
        if (glThreadExited) releaseNativeInput(input)
        else queueEvent { roundedRenderer.releaseInput(input) }
    }

    private fun publishInput(input: DecoderInput, generation: Long) {
        if (!canRender() || currentInput !== input || input.retired || input.nativeReleased.get() ||
            generation != windowGeneration || !isAttachedToWindow) {
            retireInput(input)
            return
        }
        if (publishedInput === input && publishedGeneration == generation) return
        publishedInput?.let { retireInput(it) }
        publishedInput = input
        publishedGeneration = generation
        runCatching { onSurfaceAvailable(input.surface) }.onFailure {
            Log.e(TAG, "Unable to attach rounded video input", it)
            retireInput(input)
        }
    }

    private fun releaseNativeInput(input: DecoderInput) {
        if (!input.nativeReleased.compareAndSet(false, true)) return
        input.retired = true
        input.texture.setOnFrameAvailableListener(null)
        input.surface.release()
        input.texture.release()
        inputs.remove(input)
        pendingTextureDeletes.offer(TextureHandle(input.textureId, input.contextId))
    }

    private inner class RoundedRenderer : Renderer {
        private var contextId = 0L
        private var program = 0
        private var positionLocation = -1
        private var texCoordLocation = -1
        private var matrixLocation = -1
        private var samplerLocation = -1
        private var sizeLocation = -1
        private var radiusLocation = -1
        private var viewWidth = 0
        private var viewHeight = 0
        private val positions = floatBuffer(floatArrayOf(-1f, -1f, 1f, -1f, -1f, 1f, 1f, 1f))
        private val texCoords = floatBuffer(floatArrayOf(0f, 0f, 1f, 0f, 0f, 1f, 1f, 1f))

        override fun onSurfaceCreated(gl: GL10?, config: EGLConfig?) {
            contextId++
            // 旧 context 的 GL 名称已失效，不能在新 context 中删除相同整数编号。
            program = 0
            currentInput?.let { old ->
                old.retired = true
                mainHandler.post { retireInput(old) }
            }
            currentInput = null
            GLES20.glClearColor(0f, 0f, 0f, 0f)
            GLES20.glDisable(GLES20.GL_BLEND)
            GLES20.glDisable(GLES20.GL_DEPTH_TEST)
            drainTextureDeletes()
        }

        override fun onSurfaceChanged(gl: GL10?, width: Int, height: Int) {
            viewWidth = width
            viewHeight = height
            GLES20.glViewport(0, 0, width, height)
            drainTextureDeletes()
            ensureInput()
        }

        private fun ensureInput(): DecoderInput? {
            if (!canRender() || viewWidth <= 0 || viewHeight <= 0) return null
            currentInput?.let { if (!it.retired && !it.nativeReleased.get()) return it }
            if (program == 0) {
                try {
                    program = createProgram()
                    positionLocation = GLES20.glGetAttribLocation(program, "aPosition")
                    texCoordLocation = GLES20.glGetAttribLocation(program, "aTexCoord")
                    matrixLocation = GLES20.glGetUniformLocation(program, "uTexMatrix")
                    samplerLocation = GLES20.glGetUniformLocation(program, "uVideo")
                    sizeLocation = GLES20.glGetUniformLocation(program, "uViewSize")
                    radiusLocation = GLES20.glGetUniformLocation(program, "uRadius")
                } catch (error: RuntimeException) {
                    reportOutputError("Unable to create rounded video program", error)
                    return null
                }
            }
            val ids = IntArray(1)
            GLES20.glGenTextures(1, ids, 0)
            var texture: SurfaceTexture? = null
            var surface: Surface? = null
            var registeredInput: DecoderInput? = null
            try {
                check(ids[0] != 0) { "No external OES texture" }
                GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, ids[0])
                GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
                GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
                GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
                GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
                val inputTexture = SurfaceTexture(ids[0])
                texture = inputTexture
                val inputSurface = Surface(inputTexture)
                surface = inputSurface
                val input = DecoderInput(inputTexture, inputSurface, ids[0], contextId)
                inputs.add(input)
                registeredInput = input
                currentInput = input
                inputTexture.setOnFrameAvailableListener({ changed ->
                    if (canRender() && currentInput === input && !input.retired && changed === inputTexture) {
                        input.framePending.set(true)
                        requestRender()
                    }
                }, mainHandler)
                val generation = windowGeneration
                mainHandler.post { publishInput(input, generation) }
                return input
            } catch (error: RuntimeException) {
                val failedInput = registeredInput
                if (failedInput != null) {
                    failedInput.retired = true
                    if (currentInput === failedInput) currentInput = null
                    mainHandler.post { retireInput(failedInput) }
                } else {
                    surface?.release()
                    texture?.release()
                    GLES20.glDeleteTextures(1, ids, 0)
                }
                reportOutputError("Unable to create rounded video input", error)
                return null
            }
        }

        override fun onDrawFrame(gl: GL10?) {
            GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
            drainTextureDeletes()
            val input = ensureInput() ?: return
            if (input.framePending.getAndSet(false)) {
                try {
                    input.texture.updateTexImage()
                    input.texture.getTransformMatrix(input.transform)
                    input.hasFrame = true
                } catch (error: RuntimeException) {
                    input.retired = true
                    mainHandler.post { retireInput(input) }
                    reportOutputError("Unable to update rounded video frame", error)
                    return
                }
            }
            if (!input.hasFrame || input.retired || !canRender()) return
            GLES20.glUseProgram(program)
            GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
            GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, input.textureId)
            GLES20.glUniform1i(samplerLocation, 0)
            GLES20.glUniformMatrix4fv(matrixLocation, 1, false, input.transform, 0)
            GLES20.glUniform2f(sizeLocation, viewWidth.toFloat(), viewHeight.toFloat())
            GLES20.glUniform1f(radiusLocation, radiusPx)
            positions.position(0)
            texCoords.position(0)
            GLES20.glEnableVertexAttribArray(positionLocation)
            GLES20.glEnableVertexAttribArray(texCoordLocation)
            GLES20.glVertexAttribPointer(positionLocation, 2, GLES20.GL_FLOAT, false, 0, positions)
            GLES20.glVertexAttribPointer(texCoordLocation, 2, GLES20.GL_FLOAT, false, 0, texCoords)
            GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
            GLES20.glDisableVertexAttribArray(positionLocation)
            GLES20.glDisableVertexAttribArray(texCoordLocation)
            val glError = GLES20.glGetError()
            if (glError != GLES20.GL_NO_ERROR) {
                reportOutputError("Unable to draw rounded video frame", IllegalStateException("GL error: $glError"))
                return
            }
            val generation = windowGeneration
            if (input.notifiedGeneration == generation) return
            input.notifiedGeneration = generation
            // 框架在 onDrawFrame 返回后 swap；下一轮 GL 事件才通知主线程撤掉保帧。
            // 这是已提交绘制通知，不是 SurfaceFlinger 的实际显示时间戳。
            queueEvent {
                mainHandler.post {
                    if (canRender() && currentInput === input && !input.retired &&
                        publishedInput === input && publishedGeneration == generation &&
                        windowGeneration == generation && holder.surface.isValid) {
                        runCatching { onFrameRendered(input.surface) }
                            .onFailure { Log.w(TAG, "Unable to notify rounded video frame", it) }
                    }
                }
            }
        }

        fun releaseInput(input: DecoderInput) {
            if (currentInput === input) currentInput = null
            releaseNativeInput(input)
            drainTextureDeletes()
        }

        fun releaseGlResources() {
            inputs.toList().forEach { releaseInput(it) }
            if (program != 0 && hasCurrentContext()) GLES20.glDeleteProgram(program)
            program = 0
        }

        private fun hasCurrentContext(): Boolean = EGL14.eglGetCurrentContext() != EGL14.EGL_NO_CONTEXT

        private fun drainTextureDeletes() {
            if (!hasCurrentContext()) return
            while (true) {
                val texture = pendingTextureDeletes.poll() ?: break
                if (texture.contextId == contextId) GLES20.glDeleteTextures(1, intArrayOf(texture.id), 0)
            }
        }
    }

    private fun createProgram(): Int {
        val precision = IntArray(1)
        GLES20.glGetShaderPrecisionFormat(
            GLES20.GL_FRAGMENT_SHADER, GLES20.GL_HIGH_FLOAT, IntArray(2), 0, precision, 0
        )
        // 两端 varying 精度必须一致；支持时使用 highp，避免高分辨率视频纹理坐标量化。
        val varying = if (precision[0] > 0) "varying highp vec2" else "varying mediump vec2"
        val vertex = compileShader(
            GLES20.GL_VERTEX_SHADER, VERTEX_SHADER.replace("varying mediump vec2", varying)
        )
        var fragment = 0
        var program = 0
        try {
            fragment = compileShader(
                GLES20.GL_FRAGMENT_SHADER, FRAGMENT_SHADER.replace("varying mediump vec2", varying)
            )
            program = GLES20.glCreateProgram()
            GLES20.glAttachShader(program, vertex)
            GLES20.glAttachShader(program, fragment)
            GLES20.glLinkProgram(program)
            val status = IntArray(1)
            GLES20.glGetProgramiv(program, GLES20.GL_LINK_STATUS, status, 0)
            check(status[0] == GLES20.GL_TRUE) { GLES20.glGetProgramInfoLog(program) }
            return program
        } catch (error: RuntimeException) {
            if (program != 0) GLES20.glDeleteProgram(program)
            throw error
        } finally {
            GLES20.glDeleteShader(vertex)
            if (fragment != 0) GLES20.glDeleteShader(fragment)
        }
    }

    private fun compileShader(type: Int, source: String): Int {
        val shader = GLES20.glCreateShader(type)
        GLES20.glShaderSource(shader, source)
        GLES20.glCompileShader(shader)
        val status = IntArray(1)
        GLES20.glGetShaderiv(shader, GLES20.GL_COMPILE_STATUS, status, 0)
        if (status[0] != GLES20.GL_TRUE) {
            val message = GLES20.glGetShaderInfoLog(shader)
            GLES20.glDeleteShader(shader)
            throw IllegalStateException(message)
        }
        return shader
    }

    private fun floatBuffer(values: FloatArray): FloatBuffer =
        ByteBuffer.allocateDirect(values.size * 4).order(ByteOrder.nativeOrder()).asFloatBuffer().apply {
            put(values)
            position(0)
        }

    companion object {
        private const val TAG = "NativeRoundedVideoView"
        private const val VERTEX_SHADER = """
            attribute vec4 aPosition;
            attribute vec2 aTexCoord;
            uniform mat4 uTexMatrix;
            varying mediump vec2 vTexCoord;
            varying mediump vec2 vPosition;
            void main() {
                gl_Position = aPosition;
                vTexCoord = (uTexMatrix * vec4(aTexCoord, 0.0, 1.0)).xy;
                vPosition = aPosition.xy * 0.5 + 0.5;
            }
        """
        private const val FRAGMENT_SHADER = """
            #extension GL_OES_EGL_image_external : require
            #ifdef GL_FRAGMENT_PRECISION_HIGH
            precision highp float;
            #else
            precision mediump float;
            #endif
            uniform samplerExternalOES uVideo;
            uniform vec2 uViewSize;
            uniform float uRadius;
            varying mediump vec2 vTexCoord;
            varying mediump vec2 vPosition;
            void main() {
                vec2 halfSize = uViewSize * 0.5;
                float radius = min(uRadius, min(halfSize.x, halfSize.y));
                vec2 q = abs((vPosition - 0.5) * uViewSize) - (halfSize - vec2(radius));
                float distance = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
                float alpha = radius > 0.0 ? 1.0 - smoothstep(-0.75, 0.75, distance) : 1.0;
                vec3 color = texture2D(uVideo, vTexCoord).rgb;
                gl_FragColor = vec4(color * alpha, alpha);
            }
        """
    }
}
