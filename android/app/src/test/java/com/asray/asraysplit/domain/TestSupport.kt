package com.asray.asraysplit.domain

import java.util.UUID

fun fixedIds(count: Int): List<UUID> = (0 until count).map { UUID.fromString("00000000-0000-0000-0000-%012d".format(it + 1)) }

/** Deterministic pseudo-random generator so property tests are reproducible (SplitMix64, as in the iOS tests). */
class SeededGenerator(seed: Long) {
    private var state = seed + -0x61c8864680b583ebL
    fun next(): Long {
        state += -0x61c8864680b583ebL
        var z = state
        z = (z xor (z ushr 30)) * -0x40a7b892e31b1a47L
        z = (z xor (z ushr 27)) * -0x6b2fb644ecceee15L
        return z xor (z ushr 31)
    }
    fun int(range: IntRange): Int = range.first + Math.floorMod(next(), (range.last - range.first + 1).toLong()).toInt()
    fun long(range: LongRange): Long = range.first + Math.floorMod(next(), (range.last - range.first + 1))
    fun bool(): Boolean = next() and 1L == 1L
}
