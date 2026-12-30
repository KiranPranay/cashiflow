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
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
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

    /** Where streamed replies are delivered, a token at a time. */
    const val STREAM_CHANNEL = "com.weberq.cashiflow/localai_stream"

    /** A single generation may not exceed this, however slow the device is. */
    private const val GENERATE_TIMEOUT_MS = 120_000L

    /**
     * A conversation may run far longer than a screening question.
     *
     * Screening asks for one word and gives up at two minutes. A reply of a few
     * sentences on a cold engine is model load plus a couple of hundred tokens,
     * and cutting that off at two minutes would abandon answers that were nearly
     * finished. The user can stop it at any point, which is the real limit.
     */
    private const val CHAT_TIMEOUT_MS = 300_000L

    /** Long enough to read 1.2 GB off the phone's storage, and no longer. */
    private const val WARM_TIMEOUT_MS = 60_000L

    private val worker = Executors.newSingleThreadExecutor { r ->
        Thread(r, "local-ai").apply { isDaemon = true }
    }
    private val main = Handler(Looper.getMainLooper())

    /** Reused across calls: binding and model load are the expensive parts. */
    private var taraClient: TaraCoreClient? = null
    private var aiCoreModel: GenerativeModel? = null

    /** Scope for streamed replies; one at a time, cancelled when the UI stops. */
    private val streams = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var liveStream: Job? = null

    /**
     * Whether a chat has already got the engine to a usable state in this
     * process.
     *
     * The first long prompt after the app starts fails inside the engine with
     * "llama_decode failed on prompt with code -1", every time, and the second
     * identical attempt succeeds. What runs in between is the notification
     * screener: opening the app drains the queue through the same model in
     * generations of a hundred-odd tokens each, and the chat's own prompt is
     * ten times that. The retry below has always absorbed it, at about a
     * second; this is an attempt to stop paying even that.
     */
    private var engineSettled = false

    fun register(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            handle(app, call, result)
        }
        EventChannel(messenger, STREAM_CHANNEL).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    startStream(app, arguments, events)
                }

                override fun onCancel(arguments: Any?) {
                    // The user tapped stop, or left the screen. Cancelling the
                    // collection is what ends the generation; whatever text had
                    // already arrived is kept by the Dart side.
                    liveStream?.cancel()
                    liveStream = null
                }
            },
        )
    }

    /**
     * Streams a reply for a whole conversation.
     *
     * Tara Core streams natively. AICore does not expose the same thing here, so
     * its answer arrives as a single piece — slower to appear, identical once it
     * has. Sending one piece rather than refusing keeps the Dart side from
     * needing to know which engine it is talking to.
     */
    private fun startStream(context: Context, arguments: Any?, events: EventChannel.EventSink?) {
        if (events == null) return
        @Suppress("UNCHECKED_CAST")
        val args = arguments as? Map<String, Any?> ?: emptyMap()
        val backend = args["backend"] as? String ?: ""
        val maxTokens = (args["maxTokens"] as? Int) ?: 320
        val temperature = ((args["temperature"] as? Double) ?: 0.2).toFloat()
        val messages = (args["messages"] as? List<*>).orEmpty().mapNotNull { raw ->
            val m = raw as? Map<*, *> ?: return@mapNotNull null
            val role = m["role"] as? String ?: return@mapNotNull null
            val content = m["content"] as? String ?: return@mapNotNull null
            ChatMessageParcel(role, content)
        }
        if (messages.isEmpty()) {
            main.post { events.error("LOCAL_AI", "No conversation was sent.", null); events.endOfStream() }
            return
        }

        liveStream?.cancel()
        liveStream = streams.launch {
            try {
                when (backend) {
                    BACKEND_TARACORE -> streamFromTaraCore(
                        context, messages, maxTokens, temperature, events,
                    )
                    BACKEND_AICORE -> {
                        val whole = generateAiCore(
                            context,
                            messages.joinToString("\n\n") { "${it.role}: ${it.content}" },
                            maxTokens,
                            temperature,
                        )
                        main.post { events.success(whole) }
                    }
                    else -> throw IllegalArgumentException("Unknown backend: $backend")
                }
                main.post { events.endOfStream() }
            } catch (e: CancellationException) {
                // Stopped on purpose. Not an error, and not worth a message:
                // the text so far is already on screen.
                main.post { events.endOfStream() }
            } catch (e: Throwable) {
                Log.e(TAG, "Streamed reply failed", e)
                main.post {
                    events.error("LOCAL_AI", e.message ?: e.toString(), null)
                    events.endOfStream()
                }
            }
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
            "warmUp" -> {
                // Loading the model is fifteen to twenty seconds on this phone.
                // Starting it when the chat screen opens means the first
                // question is answered by an engine that is already up, instead
                // of the person watching a spinner for their trouble.
                val backend = call.argument<String>("backend") ?: ""
                onWorker(result) { warmUp(context, backend) }
            }
            "stopStream" -> {
                liveStream?.cancel()
                liveStream = null
                result.success(true)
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

    /**
     * Streams from Tara Core, asking twice if the first attempt dies before it
     * has said anything.
     *
     * `llama_decode failed on prompt with code -1` is a known fault on this
     * phone and is already retried in the non-streaming path — see the note in
     * local_ai.dart. It shows up when a request lands too soon after another,
     * or when the model was unloaded under memory pressure between binding and
     * decoding, and the same request a moment later is answered normally. This
     * path was written without that retry, and a conversation then failed for
     * a reason the screening path had shrugged off for weeks.
     *
     * Only ever retried when nothing has been emitted. Once a token has gone
     * to the screen, asking again would append a second answer to the first.
     */
    private suspend fun streamFromTaraCore(
        context: Context,
        messages: List<ChatMessageParcel>,
        maxTokens: Int,
        temperature: Float,
        events: EventChannel.EventSink,
    ) {
        var emitted = false
        var lastFailure: Throwable? = null
        for (attempt in 0 until 2) {
            try {
                val client = obtainTaraClient(context)
                // Wait for a loaded model before the first long prompt. The
                // quiet warm-up the chat screen fires on open returns as soon
                // as the request is accepted, not when the model is resident,
                // so without this the first question can reach an engine that
                // is still getting ready. See [engineSettled].
                if (!engineSettled) {
                    try {
                        withTimeout(WARM_TIMEOUT_MS) { client.warmUp().collect {} }
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Throwable) {
                        Log.d(TAG, "Engine would not settle; asking anyway", e)
                    }
                    engineSettled = true
                }
                val active = try {
                    client.status().activeModelId
                } catch (e: Exception) {
                    Log.w(TAG, "Could not read Tara Core status", e)
                    null
                }
                withTimeout(CHAT_TIMEOUT_MS) {
                    client.chatStream(
                        messages,
                        ChatParams(
                            modelId = active,
                            maxTokens = maxTokens,
                            temperature = temperature,
                            allowAutoLoad = true,
                        ),
                    ).collect { piece ->
                        emitted = true
                        main.post { events.success(piece) }
                    }
                }
                return
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                lastFailure = e
                if (emitted || attempt == 1) break
                // Logged quietly: this is the engine's own decode fault, not
                // a fault of ours, and the second attempt has never not worked.
                Log.d(TAG, "Reply failed before it began; asking once more", e)
            }
        }
        throw lastFailure ?: IllegalStateException("The reply failed for no stated reason.")
    }

    /**
     * Asks the engine to load, without generating anything.
     *
     * Quiet on purpose: a warm-up that fails is not worth telling anybody
     * about, because the next real question will load the model anyway and
     * simply take longer.
     */
    private fun warmUp(context: Context, backend: String): Boolean = when (backend) {
        BACKEND_TARACORE -> try {
            // warmUpQuietly() reports success once the request is accepted, so
            // it says "warm" while the model is still loading from disk. The
            // flow finishes when the model is actually resident.
            runBlocking {
                withTimeout(WARM_TIMEOUT_MS) {
                    obtainTaraClient(context).warmUp().collect {}
                }
            }
            true
        } catch (e: Throwable) {
            Log.w(TAG, "Warm-up did not finish", e)
            false
        }
        // Nothing to pre-load: AICore is a shared system engine.
        BACKEND_AICORE -> aiCoreSupported
        else -> false
    }

    /** Frees both engines. Called when the app leaves the foreground. */
    fun release() {
        liveStream?.cancel()
        liveStream = null
        engineSettled = false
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
