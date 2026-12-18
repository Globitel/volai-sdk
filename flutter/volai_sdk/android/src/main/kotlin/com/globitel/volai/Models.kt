package com.globitel.volai

import org.json.JSONObject

/** Raised by the REST layer and the voice socket. */
sealed class VolaiException(message: String) : Exception(message) {
    /** Non-2xx answer; [code] and [reason] are the contract's machine-readable fields when present. */
    class Api(val status: Int, message: String, val code: String?, val reason: String?) : VolaiException("Volai API $status: $message")
    class Transport(message: String) : VolaiException(message)
    class UnsupportedTransport(val transport: String) : VolaiException("Server picked transport \"$transport\", which this SDK does not implement")
    class InvalidResponse(message: String) : VolaiException("Invalid response: $message")
    /** The server refused a submitted form (HTTP 422, `invalid_form`): [errors] holds one message per field key. Keep the form open and show them. */
    class InvalidForm(val errors: Map<String, String>, message: String) : VolaiException(message)
}

private fun JSONObject.str(key: String): String? = if (has(key) && !isNull(key)) optString(key) else null

/** Public agent information (GET /agents/{id}); [json] keeps every field. */
class PublicAgent internal constructor(val json: JSONObject) {
    val apiId: String = json.str("api_id") ?: throw VolaiException.InvalidResponse("agent lookup is missing api_id")
    val name: String = json.str("name") ?: ""
    /** Always null: the server no longer reports it. Kept so existing code compiles. */
    val architecture: String? = json.str("agentArchitecture")
    val embedMode: String = json.str("embedMode") ?: "both"
    val voiceTransports: List<String> = json.optJSONArray("voiceTransports")?.let { arr -> List(arr.length()) { arr.getString(it) } } ?: listOf("webrtc")
    val defaultVoiceTransport: String = json.str("defaultVoiceTransport") ?: "webrtc"
    val publicLinkPasswordRequired: Boolean = json.optBoolean("publicLinkPasswordRequired", false)
}

class VoiceSessionInfo internal constructor(json: JSONObject) {
    val sessionId: String = json.str("session_id") ?: throw VolaiException.InvalidResponse("voice session is missing session_id")
    val transport: String = json.str("transport") ?: throw VolaiException.InvalidResponse("voice session is missing transport")
    val wsUrl: String = json.str("ws_url") ?: throw VolaiException.InvalidResponse("voice session is missing ws_url")
    val wsToken: String = json.str("ws_token") ?: throw VolaiException.InvalidResponse("voice session is missing ws_token")
    val wsTokenExpiresIn: Int = json.optInt("ws_token_expires_in", 30)
}

class ChatSessionInfo internal constructor(json: JSONObject) {
    val sessionId: String = json.str("session_id") ?: throw VolaiException.InvalidResponse("chat session is missing session_id")
    val chatToken: String = json.str("chat_token") ?: throw VolaiException.InvalidResponse("chat session is missing chat_token")
    val eventsUrl: String = json.str("events_url") ?: throw VolaiException.InvalidResponse("chat session is missing events_url")
    val initialGreeting: Pair<String, String>? = json.optJSONObject("initial_greeting")?.let { g ->
        val id = g.str("id"); val content = g.str("content")
        if (id != null && content != null) id to content else null
    }
    val idleMinutes: Int? = if (json.has("idle_minutes") && !json.isNull("idle_minutes")) json.getInt("idle_minutes") else null
    val expiresAt: String? = json.str("expires_at")
}

/** `session.ready` from the voice socket. */
data class SessionReady(
    val sessionId: String,
    val uplinkRate: Int,
    val downlinkRate: Int,
    val frameMs: Int,
    val epoch: Int,
    val resumeToken: String,
    val graceMs: Int,
    val resumed: Boolean,
) {
    companion object {
        fun from(json: JSONObject): SessionReady = SessionReady(
            sessionId = json.str("session_id") ?: throw VolaiException.InvalidResponse("session.ready is missing session_id"),
            uplinkRate = json.optJSONObject("uplink")?.optInt("rate", AudioFrame.UPLINK_RATE) ?: AudioFrame.UPLINK_RATE,
            downlinkRate = json.optJSONObject("downlink")?.optInt("rate", AudioFrame.DOWNLINK_RATE) ?: AudioFrame.DOWNLINK_RATE,
            frameMs = json.optJSONObject("downlink")?.optInt("frame_ms", AudioFrame.FRAME_MS) ?: AudioFrame.FRAME_MS,
            epoch = json.optInt("epoch", 0) and 0xff,
            resumeToken = json.str("resume_token") ?: throw VolaiException.InvalidResponse("session.ready is missing resume_token"),
            graceMs = json.optInt("grace_ms", 15_000),
            resumed = json.optBoolean("resumed", false),
        )
    }
}

/** Inputs for POST /sessions. Only the fields you set are sent. */
data class SessionRequest(
    val agentId: String,
    val deviceId: String? = null,
    val callerName: String? = null,
    val callerPhone: String? = null,
    val callerEmail: String? = null,
    val context: Map<String, Any?>? = null,
    val verificationTokens: Map<String, Any?>? = null,
    val sessionGrant: String? = null,
    val publicLinkPassword: String? = null,
    /**
     * Chat only. What the app draws itself: any of `interactive` (questions with options),
     * `forms`, `cards`, `client_actions` (steps of a guided flow the app carries out).
     * Each arrives as an event on [ChatSession.events]; without the capability the same
     * content arrives as plain text, so an app that sets nothing keeps working.
     */
    val capabilities: List<String>? = null,
    /**
     * The language of the app's own screens, as a short tag (`ar`, `en`). When it is one of
     * the agent's languages the conversation starts and stays in it: greeting, replies and
     * translated forms. Anything else is ignored and the agent's own setting applies.
     */
    val language: String? = null,
) {
    internal fun body(type: String, transport: String?): JSONObject {
        val body = JSONObject().put("agent_id", agentId).put("type", type)
        transport?.let { body.put("transport", it) }
        deviceId?.let { body.put("device_id", it) }
        callerName?.let { body.put("caller_name", it) }
        callerPhone?.let { body.put("caller_phone", it) }
        callerEmail?.let { body.put("caller_email", it) }
        context?.let { body.put("context", JSONObject(it)) }
        verificationTokens?.let { body.put("verification_tokens", JSONObject(it)) }
        sessionGrant?.let { body.put("session_grant", it) }
        publicLinkPassword?.let { body.put("public_link_password", it) }
        if (type == "chat") capabilities?.takeIf { it.isNotEmpty() }?.let { body.put("capabilities", org.json.JSONArray(it)) }
        language?.takeIf { it.isNotBlank() }?.let { body.put("language", it) }
        return body
    }
}

/** Builds the reconnect URL from the original socket URL (same host and path, new query). */
internal fun resumeUrl(wsUrl: String, sessionId: String, resumeToken: String): String {
    val base = wsUrl.substringBefore('?')
    return "$base?resume_session=${java.net.URLEncoder.encode(sessionId, "UTF-8")}&resume_token=${java.net.URLEncoder.encode(resumeToken, "UTF-8")}"
}

/**
 * A file attached to a chat message: the `attachment` object on `human_chat` / `chat`
 * events, and what [ChatSession.uploadAttachment] returns. [url] is portal-relative;
 * use [downloadUrl] or [ChatSession.attachmentUrl] for an absolute link.
 */
/**
 * When a chat ends if nobody acts ([ChatSession.status] / [ChatSession.keepAlive]).
 * Warn the customer before [idleExpiresAtMillis] and offer to stay (WCAG 2.1 SC 2.2.1).
 */
data class ChatSessionTimeouts(
    /** The tenant's idle limit for this chat. */
    val idleTimeoutSeconds: Int,
    /** When the chat closes without activity (epoch ms); null while a human agent is on it. */
    val idleExpiresAtMillis: Long?,
    /** The chat's absolute limit (epoch ms), never extended. */
    val expiresAtMillis: Long?,
) {
    companion object {
        /** Parses the `status` / `keepalive` answer. */
        fun fromJson(json: JSONObject): ChatSessionTimeouts = ChatSessionTimeouts(
            idleTimeoutSeconds = json.optInt("idle_timeout_seconds", 0),
            idleExpiresAtMillis = parseIsoMillis(json.str("idle_expires_at")),
            expiresAtMillis = parseIsoMillis(json.str("expires_at")),
        )

        // java.time needs API 26; SimpleDateFormat's X pattern works from API 24.
        internal fun parseIsoMillis(text: String?): Long? {
            if (text.isNullOrEmpty()) return null
            for (pattern in listOf("yyyy-MM-dd'T'HH:mm:ss.SSSXXX", "yyyy-MM-dd'T'HH:mm:ssXXX")) {
                try {
                    val format = java.text.SimpleDateFormat(pattern, java.util.Locale.US)
                    format.timeZone = java.util.TimeZone.getTimeZone("UTC")
                    return format.parse(text)?.time
                } catch (_: java.text.ParseException) {
                    // try the next pattern
                }
            }
            return null
        }
    }
}

data class ChatAttachment(
    val url: String,
    val filename: String,
    val mimeType: String,
    val size: Long,
    /** Absolute URL returned by the upload; null for attachments read from events. */
    val downloadUrl: String? = null,
) {
    /** The wire shape: the `attachment` field of a message body. */
    fun toJson(): JSONObject = JSONObject().put("url", url).put("filename", filename).put("mimetype", mimeType).put("size", size)

    companion object {
        /** Parses an event's `attachment` object (`event.optJSONObject("attachment")`); null when there is none. */
        fun fromJson(json: JSONObject?): ChatAttachment? {
            val url = json?.str("url")?.takeIf { it.isNotEmpty() } ?: return null
            return ChatAttachment(url, json.str("filename") ?: "file", json.str("mimetype") ?: "application/octet-stream", json.optLong("size", 0))
        }

        private val EXTENSION_TYPES = mapOf(
            "jpg" to "image/jpeg", "jpeg" to "image/jpeg", "png" to "image/png", "gif" to "image/gif", "webp" to "image/webp",
            "wav" to "audio/wav", "mp3" to "audio/mpeg", "m4a" to "audio/mp4", "mp4" to "video/mp4", "webm" to "video/webm", "ogg" to "audio/ogg",
            "pdf" to "application/pdf", "doc" to "application/msword",
            "docx" to "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
            "xls" to "application/vnd.ms-excel", "xlsx" to "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            "txt" to "text/plain", "csv" to "text/csv",
        )

        /** MIME type from the file name for the types the server accepts; `application/octet-stream` otherwise. */
        fun guessMimeType(filename: String): String =
            EXTENSION_TYPES[filename.substringAfterLast('.', "").lowercase()] ?: "application/octet-stream"
    }
}
