package com.weberq.cashiflow

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.google.ai.edge.aicore.GenerationConfig
import com.google.ai.edge.aicore.GenerativeModel
import dev.taracore.api.ChatMessageParcel
import dev.taracore.api.TaraCoreContract
import dev.taracore.client.ChatParams
import dev.taracore.client.Constraint
import dev.taracore.client.TaraCore
import dev.taracore.client.TaraCoreClient
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout

/**
 * On-device inference for transaction screening, with no network and no API key.
 *
 * Two backends, both optional and both reported honestly by [probe] so the app can
 * offer only what this device can actually serve:
 *
 *  - **Google AICore** — Gemini Nano through the AI Edge SDK. Hardware-accelerated
 *    where the device supports it, absent everywhere else.
 *  - **Tara Core** — a separate app that holds one GGUF model for the whole device
 *    and lends it over AIDL. Works on any device that has it installed.
 *
 * Inference is blocking and slow enough to matter, so every call runs on a worker
 * thread and answers on the main thread.
 */
object LocalAiBridge {

    private const val TAG = "LocalAi"
    const val CHANNEL = "com.weberq.cashiflow/localai"

    /** Backend ids shared with the Dart side. */
    const val BACKEND_AICORE = "aicore"
    const val BACKEND_TARACORE = "taracore"

    /** A single generation may not exceed this, however slow the device is. */
    private const val GENERATE_TIMEOUT_MS = 120_000L

    private val worker = Executors.newSingleThreadExecutor { r ->
        Thread(r, "local-ai").apply { isDaemon = true }
    }
    private val main = Handler(Looper.getMainLooper())

    /** Reused across calls: binding and model load are the expensive parts. */
    private var taraClient: TaraCoreClient? = null
    private var aiCoreModel: GenerativeModel? = null

    fun register(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            handle(app, call, result)
        }
    }

    private fun handle(context: Context, call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "probe" -> onWorker(result) { probe(context) }
            "generate" -> {
                val backend = call.argument<String>("backend") ?: ""
                val prompt = call.argument<String>("prompt") ?: ""
                val maxTokens = call.argument<Int>("maxTokens") ?: 256
                val temperature = (call.argument<Double>("temperature") ?: 0.0).toFloat()
                val choices = call.argument<List<String>>("choices")
                onWorker(result) {
                    generate(context, backend, prompt, maxTokens, temperature, choices)
                }
            }
            "release" -> onWorker(result) { release(); true }
            else -> result.notImplemented()
        }
    }

    /** Runs [block] off the main thread and answers on it. */
    private fun onWorker(result: MethodChannel.Result, block: () -> Any?) {
        worker.execute {
            val answer = try {
                Result.success(block())
            } catch (e: Throwable) {
                Result.failure<Any?>(e)
            }
            main.post {
                answer.fold(
                    onSuccess = { result.success(it) },
                    onFailure = {
                        Log.e(TAG, "Local inference failed", it)
                        result.error("LOCAL_AI", it.message ?: it.toString(), null)
                    },
                )
            }
        }
    }

    // ───────────────────────────── availability ─────────────────────────────

    /**
     * What this device can actually run. Never throws: an unavailable backend is a
     * normal answer, not an error, and the app has a rules-only path regardless.
     */
    private fun probe(context: Context): Map<String, String> = mapOf(
        BACKEND_AICORE to probeAiCore(context),
        BACKEND_TARACORE to probeTaraCore(context),
        "taracoreVersion" to (TaraCore.installedVersion(context) ?: ""),
        // Shown in Settings so the user can see which model is answering.
        "taracoreModel" to (activeTaraModel(context) ?: ""),
    )

    /** The model the user has selected in Tara Core, or null. */
    private fun activeTaraModel(context: Context): String? = try {
        val client = obtainTaraClient(context)
        runBlocking { withTimeout(10_000L) { client.status().activeModelId } }
    } catch (_: Throwable) {
        null
    }

    /**
     * AICore only reveals itself by being asked to prepare. A device without Gemini
     * Nano, or one where the weights have not been fetched, fails here rather than
     * at install time.
     */
    /** AICore's SDK is compiled against API 31; below that its classes must not
     *  even be touched. */
    private val aiCoreSupported: Boolean
        get() = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S

    private fun probeAiCore(context: Context): String = if (!aiCoreSupported) {
        "unavailable:NeedsAndroid12"
    } else try {
        val model = obtainAiCoreModel(context)
        runBlocking { withTimeout(20_000L) { model.prepareInferenceEngine() } }
        "available"
    } catch (e: Throwable) {
        val name = e::class.java.simpleName
        Log.d(TAG, "AICore unavailable: $name ${e.message}")
        // The SDK distinguishes "could not be prepared yet" from "will never work",
        // but only through exception type, and the types are experimental. Report
        // the class so Settings can say something specific.
        "unavailable:$name"
    }

    private fun probeTaraCore(context: Context): String = when {
        !TaraCore.isInstalled(context) -> "not_installed"
        context.checkSelfPermission(TaraCoreContract.PERMISSION) !=
            PackageManager.PERMISSION_GRANTED -> "no_permission"
        else -> try {
            obtainTaraClient(context)
            "available"
        } catch (e: Throwable) {
            Log.d(TAG, "Tara Core unavailable: ${e.message}")
            "unavailable:${e::class.java.simpleName}"
        }
    }

    // ───────────────────────────── generation ─────────────────────────────

    /**
     * [choices], when given, restricts the answer to exactly one of those
     * strings. Tara Core compiles it to a grammar so nothing else is samplable,
     * which removes the parsing guesswork entirely — a small model can no longer
     * reply "Category: 2" when asked for a label. AICore has no equivalent, so
     * there the choices are only stated in the prompt.
     */
    private fun generate(
        context: Context,
        backend: String,
        prompt: String,
        maxTokens: Int,
        temperature: Float,
        choices: List<String>?,
    ): String = when (backend) {
        BACKEND_AICORE -> generateAiCore(context, prompt, maxTokens, temperature)
        BACKEND_TARACORE -> generateTaraCore(context, prompt, maxTokens, temperature, choices)
        else -> throw IllegalArgumentException("Unknown backend: $backend")
    }

    private fun generateAiCore(
        context: Context,
        prompt: String,
        maxTokens: Int,
        temperature: Float,
    ): String {
        check(aiCoreSupported) { "AICore needs Android 12 or newer" }
        val model = obtainAiCoreModel(context, maxTokens, temperature)
        return runBlocking {
            withTimeout(GENERATE_TIMEOUT_MS) {
                model.prepareInferenceEngine()
                model.generateContent(prompt).text.orEmpty()
            }
        }
    }

    private fun generateTaraCore(
        context: Context,
        prompt: String,
        maxTokens: Int,
        temperature: Float,
        choices: List<String>?,
    ): String {
        val client = obtainTaraClient(context)
        return runBlocking {
            withTimeout(GENERATE_TIMEOUT_MS) {
                // Ask for the model the user chose in Tara Core, not whatever
                // happens to be resident. Those differ: another app can leave a
                // different model loaded, and after an idle unload nothing is
                // loaded at all — in which case a null modelId has nothing to
                // fall back on. activeModelId is the user's actual selection.
                val active = try {
                    client.status().activeModelId
                } catch (e: Exception) {
                    Log.w(TAG, "Could not read Tara Core status", e)
                    null
                }
                client.chat(
                    listOf(ChatMessageParcel("user", prompt)),
                    ChatParams(
                        modelId = active,
                        maxTokens = maxTokens,
                        temperature = temperature,
                        // Loading the chosen model is worth the wait; answering
                        // from the wrong one is not an answer.
                        allowAutoLoad = true,
                        grammar = choices?.takeIf { it.isNotEmpty() }
                            ?.let { Constraint.oneOf(it) },
                    ),
                )
            }
        }
    }

    // ───────────────────────────── lifecycle ─────────────────────────────

    private fun obtainAiCoreModel(
        context: Context,
        maxTokens: Int = 256,
        temperature: Float = 0f,
    ): GenerativeModel {
        // Rebuilt when the caller wants different limits; the engine itself is
        // shared by AICore across apps, so this is cheap.
        aiCoreModel?.close()
        val config = GenerationConfig.Builder().apply {
            this.context = context
            this.temperature = temperature
            this.topK = 1
            this.maxOutputTokens = maxTokens
        }.build()
        return GenerativeModel(config).also { aiCoreModel = it }
    }

    private fun obtainTaraClient(context: Context): TaraCoreClient {
        taraClient?.let { return it }
        val client = TaraCoreClient(context)
        runBlocking { withTimeout(15_000L) { client.connect() } }
        taraClient = client
        return client
    }

    /** Frees both engines. Called when the app leaves the foreground. */
    fun release() {
        try {
            taraClient?.close()
        } catch (_: Throwable) {
        }
        taraClient = null
        if (aiCoreSupported) {
            try {
                aiCoreModel?.close()
            } catch (_: Throwable) {
            }
            aiCoreModel = null
        }
    }
}
