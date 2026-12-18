package com.lunatv.android.player

import android.content.Context
import android.opengl.GLES20
import androidx.annotation.OptIn
import androidx.media3.common.VideoFrameProcessingException
import androidx.media3.common.util.GlProgram
import androidx.media3.common.util.GlUtil
import androidx.media3.common.util.Size
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.BaseGlShaderProgram
import androidx.media3.effect.GlEffect
import androidx.media3.effect.GlShaderProgram
import com.lunatv.android.model.EnhanceMode

/**
 * 实时 OpenGL ES GPU 画质增强着色器（Contrast-Adaptive Sharpening + 动漫边缘锐化增强）
 * 直接挂载在 Media3 ExoPlayer 视频管线上，零拷贝在安卓 GPU 上 60fps 实时推理。
 */
@OptIn(UnstableApi::class)
class AiEnhanceGlEffect(private val mode: EnhanceMode) : GlEffect {
    override fun toGlShaderProgram(context: Context, useHdr: Boolean): GlShaderProgram {
        return AiEnhanceShaderProgram(mode, useHdr)
    }

    override fun isNoOp(inputWidth: Int, inputHeight: Int): Boolean {
        return mode == EnhanceMode.OFF
    }
}

@OptIn(UnstableApi::class)
private class AiEnhanceShaderProgram(
    private val mode: EnhanceMode,
    useHdr: Boolean
) : BaseGlShaderProgram(useHdr, /* texturePoolCapacity= */ 1) {

    private val glProgram: GlProgram
    private var texWidth = 1
    private var texHeight = 1

    init {
        try {
            glProgram = GlProgram(VERTEX_SHADER, FRAGMENT_SHADER)
            glProgram.setBufferAttribute(
                "aFramePosition",
                GlUtil.getNormalizedCoordinateBounds(),
                GlUtil.HOMOGENEOUS_COORDINATE_VECTOR_SIZE
            )
        } catch (e: Exception) {
            throw VideoFrameProcessingException(e)
        }
    }

    override fun configure(inputWidth: Int, inputHeight: Int): Size {
        texWidth = inputWidth.coerceAtLeast(1)
        texHeight = inputHeight.coerceAtLeast(1)
        return Size(texWidth, texHeight)
    }

    override fun drawFrame(inputTexId: Int, presentationTimeUs: Long) {
        try {
            glProgram.use()
            glProgram.setSamplerTexIdUniform("uTexSampler", inputTexId, 0)
            glProgram.setFloatsUniform("uTexelSize", floatArrayOf(1f / texWidth, 1f / texHeight))
            val strength = when (mode) {
                EnhanceMode.OFF -> 0f
                EnhanceMode.BALANCED -> 0.65f
                EnhanceMode.STRONG -> 1.15f
            }
            val contrast = if (mode == EnhanceMode.STRONG) 1.05f else 1.02f
            glProgram.setFloatUniform("uStrength", strength)
            glProgram.setFloatUniform("uContrast", contrast)
            glProgram.bindAttributesAndUniforms()
            GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
            GlUtil.checkGlError()
        } catch (e: Exception) {
            throw VideoFrameProcessingException(e, presentationTimeUs)
        }
    }

    override fun release() {
        super.release()
        runCatching { glProgram.delete() }
    }

    companion object {
        private const val VERTEX_SHADER = """
            #version 100
            attribute vec4 aFramePosition;
            varying vec2 vTexSamplingCoord;
            void main() {
                gl_Position = aFramePosition;
                vTexSamplingCoord = vec2(aFramePosition.x * 0.5 + 0.5, aFramePosition.y * 0.5 + 0.5);
            }
        """

        // Contrast-Adaptive Sharpening (AMD CAS + Anime edge enhancement) in GLSL ES 1.00
        private const val FRAGMENT_SHADER = """
            #version 100
            precision highp float;
            uniform sampler2D uTexSampler;
            uniform vec2 uTexelSize;
            uniform float uStrength;
            uniform float uContrast;
            varying vec2 vTexSamplingCoord;

            float luma(vec3 c) {
                return dot(c, vec3(0.299, 0.587, 0.114));
            }

            void main() {
                vec3 c = texture2D(uTexSampler, vTexSamplingCoord).rgb;
                if (uStrength <= 0.001) {
                    gl_FragColor = vec4(c, 1.0);
                    return;
                }
                vec3 n = texture2D(uTexSampler, vTexSamplingCoord + vec2(0.0, -uTexelSize.y)).rgb;
                vec3 s = texture2D(uTexSampler, vTexSamplingCoord + vec2(0.0,  uTexelSize.y)).rgb;
                vec3 w = texture2D(uTexSampler, vTexSamplingCoord + vec2(-uTexelSize.x, 0.0)).rgb;
                vec3 e = texture2D(uTexSampler, vTexSamplingCoord + vec2( uTexelSize.x, 0.0)).rgb;

                vec3 mn = min(min(min(n, s), min(w, e)), c);
                vec3 mx = max(max(max(n, s), max(w, e)), c);

                // Adaptive weight avoids haloing on sharp high-contrast anime lines
                vec3 amp = clamp(min(mn, 1.0 - mx) / max(mx, vec3(0.001)), 0.0, 1.0);
                amp = sqrt(amp);

                vec3 blur = (n + s + w + e) * 0.25;
                vec3 detail = c - blur;

                // Subtle edge-darkening boost for crisp anime outlines
                float edge = abs(luma(c) - luma(blur));
                float boost = uStrength * (1.0 + smoothstep(0.02, 0.15, edge) * 0.35);

                vec3 sharp = c + detail * amp * boost;
                sharp = (sharp - 0.5) * uContrast + 0.5;
                gl_FragColor = vec4(clamp(sharp, 0.0, 1.0), 1.0);
            }
        """
    }
}
