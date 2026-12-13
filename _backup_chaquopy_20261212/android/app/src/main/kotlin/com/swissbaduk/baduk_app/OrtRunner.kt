package com.swissbaduk.baduk_app

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import android.content.Context
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** 기록기 모델(ONNX) 실행기. 파이썬(phone.py)이 바이트로 넘기고 바이트로 받는다(배열 변환이 느려서). */
object OrtRunner {
    private val env: OrtEnvironment by lazy { OrtEnvironment.getEnvironment() }
    private val sessions = HashMap<String, OrtSession>()
    lateinit var context: Context

    @Synchronized
    private fun session(name: String): OrtSession = sessions.getOrPut(name) {
        val bytes = context.assets.open("recorder/$name.onnx").use { it.readBytes() }
        val opt = OrtSession.SessionOptions().apply {
            setIntraOpNumThreads(2)
            setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
        }
        env.createSession(bytes, opt)
    }

    @JvmStatic
    fun run(name: String, input: ByteArray, shape: IntArray): ByteArray {
        val buf = ByteBuffer.wrap(input).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer()
        val dims = LongArray(shape.size) { shape[it].toLong() }
        OnnxTensor.createTensor(env, buf, dims).use { t ->
            session(name).run(mapOf("x" to t)).use { r ->
                @Suppress("UNCHECKED_CAST")
                val v = r[0].value
                val flat = flatten(v)
                val out = ByteBuffer.allocate(flat.size * 4).order(ByteOrder.LITTLE_ENDIAN)
                out.asFloatBuffer().put(flat)
                return out.array()
            }
        }
    }

    private fun flatten(v: Any?): FloatArray {
        val acc = ArrayList<Float>()
        fun walk(o: Any?) {
            when (o) {
                is FloatArray -> o.forEach { acc.add(it) }
                is Array<*> -> o.forEach { walk(it) }
            }
        }
        walk(v)
        return acc.toFloatArray()
    }
}
