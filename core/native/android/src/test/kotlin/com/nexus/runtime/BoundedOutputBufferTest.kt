package com.nexus.runtime

import org.junit.Assert.assertEquals
import org.junit.Test

class BoundedOutputBufferTest {
    @Test
    fun overflowIsBoundedAndReportedThenDrainResets() {
        val buffer = BoundedOutputBuffer(capacity = 4)
        buffer.append("abcdef")

        assertEquals(4, buffer.length)
        assertEquals("abcd\n[output truncated: 2 characters omitted]\n", buffer.drain())
        assertEquals("", buffer.drain())

        buffer.append("ok")
        assertEquals("ok", buffer.drain())
    }

    @Test
    fun separateAppendsAfterCapacityAreCounted() {
        val buffer = BoundedOutputBuffer(capacity = 3)
        buffer.append("abc")
        buffer.append("de")
        buffer.append("fghi")

        assertEquals("abc\n[output truncated: 6 characters omitted]\n", buffer.drain())
    }
}
