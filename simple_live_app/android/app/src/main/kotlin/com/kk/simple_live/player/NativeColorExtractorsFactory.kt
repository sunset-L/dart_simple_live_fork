package com.kk.simple_live.player

import android.net.Uri
import android.util.Log
import androidx.media3.common.C
import androidx.media3.common.ColorInfo
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.ParsableByteArray
import androidx.media3.container.NalUnitUtil
import androidx.media3.extractor.DefaultExtractorsFactory
import androidx.media3.extractor.Extractor
import androidx.media3.extractor.ExtractorOutput
import androidx.media3.extractor.ExtractorsFactory
import androidx.media3.extractor.ForwardingExtractor
import androidx.media3.extractor.ForwardingExtractorOutput
import androidx.media3.extractor.ForwardingExtractorsFactory
import androidx.media3.extractor.ForwardingTrackOutput
import androidx.media3.extractor.TrackOutput
import androidx.media3.extractor.flv.FlvExtractor
import androidx.media3.extractor.text.SubtitleParser

/**
 * 补齐 FLV AVC 提取器未传递的 SPS VUI 范围和传递函数字段。
 * 在设备已启用 170M-as-sRGB 策略时，对已明确标记 BT709 的 AVC 初始化数据同步兼容。
 * 仅包装 FLV，并同步替换与初始化数据完全相同的重复 SPS；不处理其他容器或未知参数集。
 * 不改变输出 Surface，不缓存整帧或重写图像 slice。
 */
class NativeColorExtractorsFactory(
    delegate: ExtractorsFactory = DefaultExtractorsFactory()
) : ForwardingExtractorsFactory(delegate) {
    init {
        AvcSrgbDevicePolicy.preload()
    }

    override fun createExtractors(): Array<Extractor> = wrap(super.createExtractors())

    override fun createExtractors(
        uri: Uri,
        responseHeaders: Map<String, List<String>>
    ): Array<Extractor> = wrap(super.createExtractors(uri, responseHeaders))

    // 配置仍交给默认工厂处理，但保留链式调用后的颜色包装层。
    @Suppress("DEPRECATION")
    override fun experimentalSetTextTrackTranscodingEnabled(
        textTrackTranscodingEnabled: Boolean
    ): NativeColorExtractorsFactory {
        super.experimentalSetTextTrackTranscodingEnabled(textTrackTranscodingEnabled)
        return this
    }

    override fun setSubtitleParserFactory(
        subtitleParserFactory: SubtitleParser.Factory
    ): NativeColorExtractorsFactory {
        super.setSubtitleParserFactory(subtitleParserFactory)
        return this
    }

    override fun experimentalSetCodecsToParseWithinGopSampleDependencies(
        codecsToParseWithinGopSampleDependencies: Int
    ): NativeColorExtractorsFactory {
        super.experimentalSetCodecsToParseWithinGopSampleDependencies(
            codecsToParseWithinGopSampleDependencies
        )
        return this
    }

    override fun setParseHagcMetadata(parseHagcMetadata: Boolean): NativeColorExtractorsFactory {
        super.setParseHagcMetadata(parseHagcMetadata)
        return this
    }

    private fun wrap(extractors: Array<Extractor>): Array<Extractor> =
        Array(extractors.size) { index ->
            val extractor = extractors[index]
            if (extractor is FlvExtractor) ColorFlvExtractor(extractor) else extractor
        }
}

private class ColorFlvExtractor(delegate: FlvExtractor) : ForwardingExtractor(delegate) {
    private val videoTracks = mutableMapOf<Int, ColorAvcTrackOutput>()

    override fun init(output: ExtractorOutput) {
        videoTracks.clear()
        super.init(object : ForwardingExtractorOutput(output) {
            override fun track(id: Int, type: Int): TrackOutput {
                val track = super.track(id, type)
                if (type != C.TRACK_TYPE_VIDEO) return track
                return videoTracks.getOrPut(id) { ColorAvcTrackOutput(track) }
            }
        })
    }

    override fun seek(position: Long, timeUs: Long) {
        videoTracks.values.forEach { it.resetSampleDataState() }
        super.seek(position, timeUs)
    }
}

private class ColorAvcTrackOutput(delegate: TrackOutput) : ForwardingTrackOutput(delegate) {
    private var loggedColorFill = false
    private var loggedSrgbCompatibility = false
    private var loggedRepeatedSpsCompatibility = false
    private var spsReplacements: List<AvcSpsReplacement> = emptyList()
    private var expectingNalPayload = false
    private var sampleSizeDelta = 0

    override fun format(format: Format) {
        val filled = fillMissingAvcColorInfo(format)
        var compatible = applyDeviceAvcSrgbCompatibility(filled)
        spsReplacements = if (compatible !== filled) {
            repeatedAvcSpsReplacements(filled.initializationData, compatible.initializationData)
        } else emptyList()
        // 无法建立精确的参数集映射时，也不只改初始化数据，以免产生两套标记。
        if (compatible !== filled && spsReplacements.isEmpty()) compatible = filled
        resetSampleDataState()
        super.format(compatible)
        if (filled !== format && !loggedColorFill) {
            loggedColorFill = true
            val before = format.colorInfo
            val after = filled.colorInfo ?: return
            // 仅记录颜色枚举值，不记录 Format、媒体地址或请求头。
            Log.i("NativeColorExtractors", "补齐 FLV AVC 颜色标记：" +
                "range=${before?.colorRange ?: Format.NO_VALUE}->${after.colorRange}, " +
                "transfer=${before?.colorTransfer ?: Format.NO_VALUE}->${after.colorTransfer}")
        }
        if (compatible !== filled && !loggedSrgbCompatibility) {
            loggedSrgbCompatibility = true
            Log.i("NativeColorExtractors", "按设备 170M-as-sRGB 策略同步 FLV AVC 初始化颜色标记")
        }
    }

    override fun sampleData(data: ParsableByteArray, length: Int) {
        // FLV reader 使用两参重载；ForwardingTrackOutput 不会自动转调本类三参重载。
        sampleData(data, length, TrackOutput.SAMPLE_DATA_PART_MAIN)
    }

    override fun sampleData(data: ParsableByteArray, length: Int, sampleDataPart: Int) {
        if (spsReplacements.isEmpty() || sampleDataPart != TrackOutput.SAMPLE_DATA_PART_MAIN) {
            expectingNalPayload = false
            super.sampleData(data, length, sampleDataPart)
            return
        }
        val start = data.position
        val bytes = data.data
        // Media3 1.11.1 FLV AVC 每个 NAL 先写四字节起始码，再一次写完整 payload。
        val isPayload = expectingNalPayload
        expectingNalPayload = false
        if (isPayload && length > 0 && length <= data.bytesLeft() &&
            bytes[start].toInt() and 0x1f == NalUnitUtil.H264_NAL_UNIT_TYPE_SPS) {
            val replacement = spsReplacements.firstOrNull { candidate ->
                candidate.original.size == length && candidate.original.indices.all { index ->
                    candidate.original[index] == bytes[start + index]
                }
            }
            if (replacement != null) {
                data.skipBytes(length)
                super.sampleData(
                    ParsableByteArray(replacement.compatible),
                    replacement.compatible.size,
                    sampleDataPart
                )
                sampleSizeDelta += replacement.compatible.size - length
                if (!loggedRepeatedSpsCompatibility) {
                    loggedRepeatedSpsCompatibility = true
                    Log.i("NativeColorExtractors", "同步 FLV AVC 重复 SPS 颜色标记")
                }
                return
            }
        }
        if (!isPayload && length == 4 && data.bytesLeft() >= 4 &&
            bytes[start].toInt() == 0 && bytes[start + 1].toInt() == 0 &&
            bytes[start + 2].toInt() == 0 && bytes[start + 3].toInt() == 1) {
            expectingNalPayload = true
        }
        // 非 SPS、未知/变化的 SPS 及任何不符合 FLV 分块契约的内容原样转发。
        super.sampleData(data, length, sampleDataPart)
    }

    override fun sampleMetadata(
        timeUs: Long,
        flags: Int,
        size: Int,
        offset: Int,
        cryptoData: TrackOutput.CryptoData?
    ) {
        // 转义字节数量可能因 transfer 的八个位变化而改变；同步实际样本长度。
        val adjustedSize = size + sampleSizeDelta
        resetSampleDataState()
        super.sampleMetadata(timeUs, flags, adjustedSize, offset, cryptoData)
    }

    fun resetSampleDataState() {
        sampleSizeDelta = 0
        expectingNalPayload = false
    }
}

private data class AvcSpsReplacement(val original: ByteArray, val compatible: ByteArray)

private fun repeatedAvcSpsReplacements(
    original: List<ByteArray>,
    compatible: List<ByteArray>
): List<AvcSpsReplacement> {
    if (original.size != compatible.size) return emptyList()
    val replacements = mutableListOf<AvcSpsReplacement>()
    for (index in original.indices) {
        if (original[index] === compatible[index]) continue
        // AvcConfig 的每个 CSD 条目是一个带 Annex-B 起始码的 SPS 或 PPS。
        // 其他形态保守跳过整组，不扩大到未知/动态参数集的改写。
        val before = singleAvcSpsPayload(original[index]) ?: return emptyList()
        val after = singleAvcSpsPayload(compatible[index]) ?: return emptyList()
        replacements.add(AvcSpsReplacement(before, after))
    }
    return replacements
}

private fun singleAvcSpsPayload(data: ByteArray): ByteArray? {
    val start = NalUnitUtil.findNalUnit(data, 0, data.size, BooleanArray(3))
    if (start >= data.size || start + 3 >= data.size) return null
    if (NalUnitUtil.getNalUnitType(data, start) != NalUnitUtil.H264_NAL_UNIT_TYPE_SPS) return null
    val payload = start + 3
    val end = NalUnitUtil.findNalUnit(data, payload + 1, data.size, BooleanArray(3))
    if (end != data.size) return null
    return data.copyOfRange(payload, end)
}

private fun applyDeviceAvcSrgbCompatibility(format: Format): Format {
    if (format.sampleMimeType != MimeTypes.VIDEO_H264 || format.drmInitData != null) return format
    val color = format.colorInfo ?: return format
    if (color.hdrStaticInfo != null || color.colorTransfer != C.COLOR_TRANSFER_SDR ||
        (color.colorSpace != Format.NO_VALUE && color.colorSpace != C.COLOR_SPACE_BT709) ||
        (color.lumaBitdepth != Format.NO_VALUE && color.lumaBitdepth != 8) ||
        (color.chromaBitdepth != Format.NO_VALUE && color.chromaBitdepth != 8)) return format
    if (!AvcSrgbDevicePolicy.isEnabled()) return format

    val initializationData = AvcSrgbCompatibility.rewriteInitializationData(format.initializationData)
    if (initializationData === format.initializationData) return format
    return format.buildUpon()
        .setInitializationData(initializationData)
        // 仅同步 transfer；保留原有 range、primaries/matrix、位深与其他字段。
        .setColorInfo(color.buildUpon().setColorTransfer(C.COLOR_TRANSFER_SRGB).build())
        .build()
}

private fun fillMissingAvcColorInfo(format: Format): Format {
    if (format.sampleMimeType != MimeTypes.VIDEO_H264) return format
    val original = format.colorInfo
    val originalRange = original?.colorRange ?: Format.NO_VALUE
    val originalTransfer = original?.colorTransfer ?: Format.NO_VALUE
    if (originalRange != Format.NO_VALUE && originalTransfer != Format.NO_VALUE) return format

    return try {
        val sps = firstAvcSps(format.initializationData) ?: return format
        // 与 Media3 HLS 的 SPS 解析保持一致：未声明 VUI 的字段仍为 NO_VALUE。
        // 该解析器不单独暴露 matrix_coeffs，不补 colorSpace，避免隐含改变矩阵。
        val colorRange = if (originalRange == Format.NO_VALUE) sps.colorRange else originalRange
        val colorTransfer =
            if (originalTransfer == Format.NO_VALUE) sps.colorTransfer else originalTransfer
        if (colorRange == originalRange && colorTransfer == originalTransfer) return format

        // buildUpon 保留已有 HDR 静态信息、位深及其他 ColorInfo 字段。
        val colorInfo = (original?.buildUpon() ?: ColorInfo.Builder())
            .setColorRange(colorRange)
            .setColorTransfer(colorTransfer)
            .build()
        format.buildUpon().setColorInfo(colorInfo).build()
    } catch (_: RuntimeException) {
        // 截断或损坏的 CSD 不应因可选元数据补齐而中断原有播放路径。
        format
    }
}

private fun firstAvcSps(initializationData: List<ByteArray>): NalUnitUtil.SpsData? {
    for (data in initializationData) {
        var nalStart = NalUnitUtil.findNalUnit(data, 0, data.size, BooleanArray(3))
        while (nalStart < data.size) {
            // findNalUnit 返回三字节起始码位置，四字节 Annex-B 起始码也由它识别。
            val headerOffset = nalStart + 3
            if (headerOffset >= data.size) break
            val nalEnd = NalUnitUtil.findNalUnit(
                data, headerOffset + 1, data.size, BooleanArray(3)
            )
            if (NalUnitUtil.getNalUnitType(data, nalStart) == NalUnitUtil.H264_NAL_UNIT_TYPE_SPS) {
                // 与 AvcConfig 相同，只使用首个 SPS，不混合不同参数集的颜色字段。
                return NalUnitUtil.parseSpsNalUnit(data, headerOffset, nalEnd)
            }
            nalStart = nalEnd
        }
    }
    return null
}
