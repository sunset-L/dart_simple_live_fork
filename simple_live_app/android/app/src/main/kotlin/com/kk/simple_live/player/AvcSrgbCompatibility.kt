package com.kk.simple_live.player

import java.io.ByteArrayOutputStream

/**
 * 供已确认将 170M 当作 sRGB 显示的设备使用；设备条件由调用方判断。
 * 只调整 Annex-B 初始化数据中显式 BT.709、8 位 AVC SPS 的 transfer 标记。
 * 不修改 range、色域、矩阵、位深、PPS 或图像 slice，不参与逐帧处理。
 */
internal object AvcSrgbCompatibility {
    private const val MAX_INITIALIZATION_BYTES = 1024 * 1024
    private const val MAX_INITIALIZATION_ENTRIES = 512
    private const val MAX_SPS_BYTES = 65535
    private val extendedProfiles = setOf(100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135)
    private val supportedLevels = setOf(9, 10, 11, 12, 13, 20, 21, 22, 30, 31, 32, 40, 41, 42, 50, 51, 52, 60, 61, 62)

    /**
     * 全部 SPS 均符合条件才返回新 List。无 SPS、未知语法、非 8 位、颜色不符或截断时，
     * 返回传入的同一个 List（可用 === 判断），且从不修改其中任何原 ByteArray。
     */
    fun rewriteInitializationData(initializationData: List<ByteArray>): List<ByteArray> {
        if (initializationData.isEmpty() || initializationData.size > MAX_INITIALIZATION_ENTRIES) {
            return initializationData
        }
        if (initializationData.sumOf { it.size.toLong() } > MAX_INITIALIZATION_BYTES) {
            return initializationData
        }
        return try {
            var spsCount = 0
            val rewritten = ArrayList<ByteArray>(initializationData.size)
            for (data in initializationData) {
                val result = rewriteAnnexB(data)
                rewritten.add(result.data)
                spsCount += result.spsCount
            }
            if (spsCount > 0) rewritten else initializationData
        } catch (_: RuntimeException) {
            // 元数据兼容不能使原本可播放的未知/损坏输入中断，也不能部分重标多个 SPS。
            initializationData
        }
    }

    private data class StartCode(val offset: Int, val length: Int)
    private data class RewriteResult(val data: ByteArray, val spsCount: Int)

    private fun rewriteAnnexB(data: ByteArray): RewriteResult {
        var start = findStartCode(data, 0) ?: throw IllegalArgumentException()
        // Annex-B 可有 leading_zero_8bits，但不能把 AVCC 长度前缀或裸 NAL 当作起始码。
        for (index in 0 until start.offset) require(data[index].toInt() == 0)
        var output: ByteArrayOutputStream? = null
        var copiedUntil = 0
        var spsCount = 0
        while (true) {
            val headerOffset = start.offset + start.length
            require(headerOffset < data.size)
            val next = findStartCode(data, headerOffset + 1)
            val nalEnd = next?.offset ?: data.size
            val header = data[headerOffset].toInt() and 0xff
            val nalType = header and 0x1f
            require(header and 0x80 == 0)
            // 仅识别普通 AVC；subset/扩展 SPS 等未知参数集整组回退。
            require(nalType in 1..12)
            if (nalType == 7) {
                require(header and 0x60 != 0)
                val payloadStart = headerOffset + 1
                var payloadEnd = nalEnd
                // Annex-B 的 trailing_zero_8bits 不属于 SPS RBSP，原样保留在输出中。
                while (payloadEnd > payloadStart && data[payloadEnd - 1].toInt() == 0) payloadEnd--
                require(payloadEnd > payloadStart && payloadEnd - payloadStart <= MAX_SPS_BYTES)
                val rbsp = unescape(data, payloadStart, payloadEnd)
                val transferOffset = locateTransfer(rbsp)
                writeBits(rbsp, transferOffset, 13, 8)
                val escaped = escape(rbsp)
                val target = output ?: ByteArrayOutputStream(data.size).also { output = it }
                target.write(data, copiedUntil, payloadStart - copiedUntil)
                target.write(escaped, 0, escaped.size)
                copiedUntil = payloadEnd
                spsCount++
            }
            if (next == null) break
            start = next
        }
        val target = output ?: return RewriteResult(data, 0)
        target.write(data, copiedUntil, data.size - copiedUntil)
        return RewriteResult(target.toByteArray(), spsCount)
    }

    private fun findStartCode(data: ByteArray, from: Int): StartCode? {
        var index = from
        while (index + 2 < data.size) {
            if (data[index].toInt() == 0 && data[index + 1].toInt() == 0) {
                if (data[index + 2].toInt() == 1) return StartCode(index, 3)
                if (index + 3 < data.size && data[index + 2].toInt() == 0 &&
                    data[index + 3].toInt() == 1) {
                    return StartCode(index, 4)
                }
            }
            index++
        }
        return null
    }

    private fun unescape(data: ByteArray, start: Int, end: Int): ByteArray {
        val output = ByteArrayOutputStream(end - start)
        var zeros = 0
        var index = start
        while (index < end) {
            val value = data[index].toInt() and 0xff
            if (zeros == 2) {
                if (value == 3) {
                    require(index + 1 < end && (data[index + 1].toInt() and 0xff) <= 3)
                    zeros = 0
                    index++
                    continue
                }
                require(value > 3)
            }
            output.write(value)
            zeros = if (value == 0) zeros + 1 else 0
            index++
        }
        return output.toByteArray()
    }

    private fun escape(rbsp: ByteArray): ByteArray {
        val output = ByteArrayOutputStream(rbsp.size + 8)
        var zeros = 0
        for (byte in rbsp) {
            val value = byte.toInt() and 0xff
            if (zeros == 2 && value <= 3) {
                output.write(3)
                zeros = 0
            }
            output.write(value)
            zeros = if (value == 0) zeros + 1 else 0
        }
        return output.toByteArray()
    }

    /** 完整验证 SPS/VUI/HRD 和 trailing bits 后，才允许改动早先定位的 transfer 八个位。 */
    private fun locateTransfer(rbsp: ByteArray): Int {
        val bits = BitReader(rbsp)
        val profile = bits.readBits(8)
        require(bits.readBits(8) and 3 == 0) // reserved_zero_2bits
        require(bits.readBits(8) in supportedLevels)
        bits.readUnsignedExpGolomb(31) // seq_parameter_set_id
        if (profile in extendedProfiles) {
            val chromaFormat = bits.readUnsignedExpGolomb(3)
            if (chromaFormat == 3) bits.readFlag() // separate_colour_plane_flag
            require(bits.readUnsignedExpGolomb(6) == 0) // bit_depth_luma_minus8
            require(bits.readUnsignedExpGolomb(6) == 0) // bit_depth_chroma_minus8
            bits.readFlag() // qpprime_y_zero_transform_bypass_flag
            if (bits.readFlag()) {
                val count = if (chromaFormat == 3) 12 else 8
                repeat(count) { index ->
                    if (bits.readFlag()) skipScalingList(bits, if (index < 6) 16 else 64)
                }
            }
        } else {
            require(profile == 66 || profile == 77 || profile == 88)
        }
        bits.readUnsignedExpGolomb(12) // log2_max_frame_num_minus4
        when (bits.readUnsignedExpGolomb(2)) {
            0 -> bits.readUnsignedExpGolomb(12) // log2_max_pic_order_cnt_lsb_minus4
            1 -> {
                bits.readFlag() // delta_pic_order_always_zero_flag
                bits.readSignedExpGolomb()
                bits.readSignedExpGolomb()
                repeat(bits.readUnsignedExpGolomb(255)) { bits.readSignedExpGolomb() }
            }
        }
        val maxReferenceFrames = bits.readUnsignedExpGolomb(16)
        bits.readFlag() // gaps_in_frame_num_value_allowed_flag
        bits.readUnsignedExpGolomb(65535) // pic_width_in_mbs_minus1
        bits.readUnsignedExpGolomb(65535) // pic_height_in_map_units_minus1
        if (!bits.readFlag()) bits.readFlag() // frame_mbs_only / mb_adaptive_frame_field
        bits.readFlag() // direct_8x8_inference_flag
        if (bits.readFlag()) repeat(4) { bits.readUnsignedExpGolomb(65535) }
        require(bits.readFlag()) // 必须显式有 VUI。
        if (bits.readFlag()) {
            val aspectRatioIdc = bits.readBits(8)
            if (aspectRatioIdc == 255) {
                require(bits.readBits(16) > 0 && bits.readBits(16) > 0)
            } else {
                require(aspectRatioIdc in 0..16)
            }
        }
        if (bits.readFlag()) bits.readFlag() // overscan_info_present / overscan_appropriate
        require(bits.readFlag()) // video_signal_type_present_flag
        require(bits.readBits(3) <= 5) // video_format；6/7 为保留值。
        bits.readFlag() // video_full_range_flag 原样保留。
        require(bits.readFlag()) // colour_description_present_flag
        require(bits.readBits(8) == 1) // colour_primaries: BT.709
        val transferOffset = bits.position
        require(bits.readBits(8) == 1) // transfer_characteristics: BT.709
        require(bits.readBits(8) == 1) // matrix_coefficients: BT.709
        validateVuiRemainder(bits, maxReferenceFrames)
        bits.requireTrailingBits()
        return transferOffset
    }

    private fun skipScalingList(bits: BitReader, count: Int) {
        var lastScale = 8
        var nextScale = 8
        repeat(count) {
            if (nextScale != 0) {
                val deltaScale = bits.readSignedExpGolomb()
                require(deltaScale in -128..127)
                nextScale = (lastScale + deltaScale + 256) % 256
            }
            if (nextScale != 0) lastScale = nextScale
        }
    }

    private fun validateVuiRemainder(bits: BitReader, maxReferenceFrames: Int) {
        if (bits.readFlag()) {
            bits.readUnsignedExpGolomb(5) // chroma_sample_loc_type_top_field
            bits.readUnsignedExpGolomb(5) // chroma_sample_loc_type_bottom_field
        }
        if (bits.readFlag()) {
            require(bits.readUnsigned32() > 0) // num_units_in_tick
            require(bits.readUnsigned32() > 0) // time_scale
            bits.readFlag() // fixed_frame_rate_flag
        }
        val nalHrd = bits.readFlag()
        if (nalHrd) skipHrd(bits)
        val vclHrd = bits.readFlag()
        if (vclHrd) skipHrd(bits)
        if (nalHrd || vclHrd) bits.readFlag() // low_delay_hrd_flag
        bits.readFlag() // pic_struct_present_flag
        if (bits.readFlag()) {
            bits.readFlag() // motion_vectors_over_pic_boundaries_flag
            repeat(4) { bits.readUnsignedExpGolomb(16) }
            val maxReorderFrames = bits.readUnsignedExpGolomb(16)
            val maxBuffering = bits.readUnsignedExpGolomb(16)
            require(maxReorderFrames <= maxBuffering && maxReferenceFrames <= maxBuffering)
        }
    }

    private fun skipHrd(bits: BitReader) {
        val cpbCount = bits.readUnsignedExpGolomb(31) + 1
        bits.readBits(4) // bit_rate_scale
        bits.readBits(4) // cpb_size_scale
        repeat(cpbCount) {
            bits.readUnsignedExpGolomb()
            bits.readUnsignedExpGolomb()
            bits.readFlag() // cbr_flag
        }
        repeat(4) { bits.readBits(5) }
    }

    private fun writeBits(data: ByteArray, offset: Int, value: Int, count: Int) {
        repeat(count) { index ->
            val position = offset + index
            val shift = 7 - position % 8
            val original = data[position / 8].toInt() and 0xff
            val bit = (value ushr (count - index - 1)) and 1
            data[position / 8] = ((original and (1 shl shift).inv()) or (bit shl shift)).toByte()
        }
    }

    private class BitReader(private val data: ByteArray) {
        var position = 0
            private set

        fun readBits(count: Int): Int {
            require(count in 0..31 && count <= data.size * 8 - position)
            var value = 0
            repeat(count) {
                value = (value shl 1) or
                    ((data[position / 8].toInt() ushr (7 - position % 8)) and 1)
                position++
            }
            return value
        }

        fun readFlag(): Boolean = readBits(1) != 0

        fun readUnsigned32(): Long = (readBits(16).toLong() shl 16) or readBits(16).toLong()

        fun readUnsignedExpGolomb(max: Int = Int.MAX_VALUE): Int {
            var zeros = 0
            while (!readFlag()) {
                zeros++
                require(zeros <= 30)
            }
            val value = ((1L shl zeros) - 1) + readBits(zeros)
            require(value <= max)
            return value.toInt()
        }

        fun readSignedExpGolomb(): Int {
            val value = readUnsignedExpGolomb()
            return if (value and 1 == 0) -(value / 2) else value / 2 + 1
        }

        fun requireTrailingBits() {
            require(readFlag()) // rbsp_stop_one_bit
            while (position % 8 != 0) require(!readFlag())
            require(position == data.size * 8)
        }
    }
}
