package com.nexus.runtime

/** A bounded channel buffer that makes any discarded output visible to the user. */
internal class BoundedOutputBuffer(private val capacity: Int = 65_536) {
    private val text = StringBuilder()
    private var dropped = 0L

    init {
        require(capacity > 0)
    }

    fun append(chunk: String) {
        val accepted = minOf(chunk.length, capacity - text.length)
        if (accepted > 0) text.append(chunk, 0, accepted)
        dropped += chunk.length - accepted
    }

    fun drain(): String {
        if (text.isEmpty() && dropped == 0L) return ""
        val result = buildString {
            append(text)
            if (dropped > 0) append("\n[output truncated: ").append(dropped).append(" characters omitted]\n")
        }
        text.setLength(0)
        dropped = 0
        return result
    }

    fun clear() {
        text.setLength(0)
        dropped = 0
    }

    val length: Int get() = text.length
}
