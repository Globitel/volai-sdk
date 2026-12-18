package com.globitel.volai

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ChatSessionTimeoutsTest {
    @Test
    fun parsesTheStatusAnswer() {
        val t = ChatSessionTimeouts.fromJson(JSONObject(
            """{"ok":true,"session_id":"s","idle_timeout_seconds":900,"idle_expires_at":"2026-12-18T06:35:32.762Z","expires_at":"2026-12-18T14:32:49Z"}"""
        ))
        assertEquals(900, t.idleTimeoutSeconds)
        assertEquals(1797575732762L, t.idleExpiresAtMillis)
        assertEquals(1797604369000L, t.expiresAtMillis)
    }

    @Test
    fun noIdleExpiryWhileAHumanAgentHoldsTheChat() {
        val t = ChatSessionTimeouts.fromJson(JSONObject(
            """{"idle_timeout_seconds":900,"idle_expires_at":null,"expires_at":"2026-12-18T14:32:49.024Z"}"""
        ))
        assertNull(t.idleExpiresAtMillis)
        assertEquals(1797604369024L, t.expiresAtMillis)
    }
}
